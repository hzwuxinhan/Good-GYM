"""Export this repository's frozen RTMPose-t and a trained temporal head as one iOS 17 ML Program."""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import tempfile

import coremltools as ct
from coremltools.converters.mil import Builder as mb
import numpy as np
import onnx
from onnx import helper, numpy_helper
from release import approve


# The lowering below implements the attributes of this specific opset-11 graph.
# Reject other graphs instead of silently assuming matching padding, strides or SimCC decoding.
POSE_SHA256 = "a6c2f6a3896a4d51131d14d7a80a3d08b50f559af5a58a45d5b098aef510a70f"
PREPROCESSING = "rtmpose_rgb_coco17_v1"


def read_head(path):
    raw = path.read_bytes()
    head = json.loads(raw)
    if head["schema_version"] != 1 or head["pose_sha256"] != POSE_SHA256:
        raise ValueError("Head must use schema_version=1 and the repository RTMPose-t weights")
    for key in ("exercise", "view", "criterion"):
        if not isinstance(head[key], str) or not head[key].strip():
            raise ValueError(f"Missing {key}")
    joints = head["required_joints"]
    if not isinstance(joints, list) or not joints or any(type(j) is not int or not 0 <= j < 17 for j in joints):
        raise ValueError("required_joints must contain COCO indices from 0 to 16")
    if not 0 < head["threshold"] < 1:
        raise ValueError("threshold must be between 0 and 1")
    if head.get("validated_for_cues", False) is not False:
        raise ValueError("Training heads cannot approve speech. Supply a separate --release-approval file.")
    w1, b1, w2, b2 = (np.asarray(head[k], dtype=np.float32) for k in ("w1", "b1", "w2", "b2"))
    if b1.ndim != 1 or not len(b1) or w1.shape != (32 * 51, len(b1)) or w2.shape != (len(b1), 1) or b2.shape != (1,):
        raise ValueError("Temporal head dimensions do not match the 32x51 streaming contract")
    if not all(np.isfinite(w).all() for w in (w1, b1, w2, b2)):
        raise ValueError("Non-finite head weights")
    manifest = {k: head[k] for k in ("schema_version", "pose_sha256", "exercise", "view", "criterion",
                                      "required_joints", "threshold")}
    manifest.update(model_id=hashlib.sha256(raw).hexdigest(), preprocessing=PREPROCESSING,
                    validated_for_cues=False)
    for key in ("model_release", "cue_zh"):
        if key in head:
            manifest[key] = head[key]
    detector_keys = ("detector_sha256", "detector_preprocessing", "detector_selection")
    if any(k in head for k in detector_keys):
        if not all(isinstance(head.get(k), str) and head[k].strip() for k in detector_keys):
            raise ValueError("Head has incomplete detector provenance")
        manifest.update({k: head[k] for k in detector_keys})
    return manifest, (w1, b1, w2, b2)


def mil_padding(attrs):
    top, left, bottom, right = attrs["pads"]
    return [top, bottom, left, right]


def convert_node(node, values):
    a = {attr.name: helper.get_attribute_value(attr) for attr in node.attribute}
    op = node.op_type
    args = [values[key] for key in node.input if key]
    x = args[0]
    binary = {"Add": mb.add, "Mul": mb.mul, "Div": mb.real_div, "MatMul": mb.matmul}
    if op in binary:
        return binary[op](x=x, y=args[1])
    if op == "Conv":
        return mb.conv(x=x, weight=args[1], bias=args[2], strides=a["strides"], groups=a["group"],
                       dilations=a["dilations"], pad_type="custom", pad=mil_padding(a))
    if op == "MaxPool":
        return mb.max_pool(x=x, kernel_sizes=a["kernel_shape"], strides=a["strides"], pad_type="custom",
                           pad=mil_padding(a), ceil_mode=bool(a["ceil_mode"]))
    if op == "GlobalAveragePool":
        return mb.reduce_mean(x=x, axes=[2, 3], keep_dims=True)
    if op == "HardSigmoid":
        return mb.sigmoid_hard(x=x, alpha=a["alpha"], beta=0.5)
    if op == "Sigmoid":
        return mb.sigmoid(x=x)
    if op == "Relu":
        return mb.relu(x=x)
    if op == "Concat":
        if all(isinstance(t, np.ndarray) for t in args):
            return np.concatenate(args, axis=a["axis"])
        return mb.concat(values=args, axis=a["axis"])
    if op == "Shape":
        return np.asarray(x.shape, dtype=np.int32)
    if op == "Slice":
        # Only the compile-time shape slice is present in this graph.
        result = [slice(None)] * x.ndim
        for axis, start, end in zip(args[3], args[1], args[2], strict=True):
            result[axis] = slice(start, end)
        return x[tuple(result)]
    if op == "Reshape":
        return mb.reshape(x=x, shape=args[1])
    if op == "ReduceSum":
        return mb.reduce_sum(x=x, axes=a["axes"], keep_dims=bool(a["keepdims"]))
    if op == "Sqrt":
        return mb.sqrt(x=x)
    if op == "Clip":
        return mb.maximum(x=x, y=args[1])  # repository graph only sets the lower bound
    if op == "Split":
        return mb.split(x=x, axis=a["axis"], split_sizes=a["split"])
    if op == "Squeeze":
        return mb.squeeze(x=x, axes=a["axes"])
    if op == "Unsqueeze":
        return mb.expand_dims(x=x, axes=a["axes"])
    if op == "Transpose":
        return mb.transpose(x=x, perm=a["perm"])
    raise ValueError(f"Unsupported ONNX op {op!r}")


def pose_outputs(graph, crop):
    values = {v.name: numpy_helper.to_array(v) for v in graph.initializer}
    values[graph.input[0].name] = crop
    for node in graph.node:
        result = convert_node(node, values)
        if len(node.output) == 1:
            values[node.output[0]] = result
        else:
            values.update(zip(node.output, result, strict=True))
    return values["simcc_x"], values["simcc_y"]


def axis_outputs(simcc, bins):
    peak = mb.reduce_argmax(x=simcc, axis=2)
    coordinate = mb.mul(x=mb.cast(x=peak, dtype="fp32"), y=np.float32(1 / bins))
    return mb.squeeze(x=coordinate, axes=[0]), mb.squeeze(x=mb.reduce_max(x=simcc, axes=[2]), axes=[0])


def features(xy, confidence, required_joints):
    pixels = mb.mul(x=xy, y=np.array([192, 256], np.float32))
    hip = mb.reduce_mean(x=mb.gather(x=pixels, axis=0, indices=[11, 12]), axes=[0])
    shoulder = mb.reduce_mean(x=mb.gather(x=pixels, axis=0, indices=[5, 6]), axes=[0])
    delta = mb.sub(x=shoulder, y=hip)
    length = mb.sqrt(x=mb.reduce_sum(x=mb.square(x=delta), axes=[0]))
    minimum_torso_conf = mb.reduce_min(x=mb.gather(x=confidence, axis=0, indices=[5, 6, 11, 12]), axes=[0])
    torso_ok = mb.logical_and(x=mb.greater_equal(x=minimum_torso_conf, y=0.3), y=mb.greater_equal(x=length, y=1.0))
    joint_ok = mb.logical_and(x=mb.greater_equal(x=confidence, y=0.3), y=torso_ok)
    mask = mb.expand_dims(x=mb.cast(x=joint_ok, dtype="fp32"), axes=[1])
    relative = mb.real_div(x=mb.sub(x=pixels, y=hip), y=mb.maximum(x=length, y=1.0))
    coords = mb.mul(x=mb.clip(x=relative, alpha=-4.0, beta=4.0), y=mask)
    row = mb.reshape(x=mb.concat(values=[coords, mask], axis=1), shape=[1, 51])
    required = mb.gather(x=mask, axis=0, indices=required_joints)
    observable = mb.reduce_min(x=required, axes=[0], name="observable")
    return row, observable


def decode_pose(graph, crop):
    simcc_x, simcc_y = pose_outputs(graph, crop)
    x, max_x = axis_outputs(simcc_x, 384)
    y, max_y = axis_outputs(simcc_y, 512)
    confidence = mb.mul(x=mb.add(x=max_x, y=max_y), y=0.5)
    xy = mb.stack(values=[x, y], axis=1)
    keypoints = mb.concat(values=[xy, mb.expand_dims(x=confidence, axes=[1])], axis=1, name="keypoints")
    return keypoints, xy, confidence


def pose_program(graph):
    @mb.program(input_specs=[mb.TensorSpec(shape=(1, 3, 256, 192))], opset_version=ct.target.iOS17)
    def pose(crop):
        keypoints, _, _ = decode_pose(graph, crop)
        return keypoints

    return pose


def combined_program(graph, manifest, weights):
    @mb.program(input_specs=[mb.TensorSpec(shape=(1, 3, 256, 192)), mb.TensorSpec(shape=(31, 51))],
                opset_version=ct.target.iOS17)
    def stream(crop, history):
        keypoints, xy, confidence = decode_pose(graph, crop)
        row, observable = features(xy, confidence, manifest["required_joints"])
        window = mb.concat(values=[history, row], axis=0)
        next_history = mb.slice_by_index(x=window, begin=[1, 0], end=[32, 51], name="next_history")
        w1, b1, w2, b2 = weights
        hidden = mb.relu(x=mb.linear(x=mb.reshape(x=window, shape=[1, 1632]), weight=w1.T, bias=b1))
        logits = mb.linear(x=hidden, weight=w2.T, bias=b2)
        error_probability = mb.sigmoid(x=mb.reshape(x=logits, shape=[1]), name="error_probability")
        return keypoints, next_history, error_probability, observable

    return stream


def check_native(package, pose, crops, manifest=None, weights=None):
    """Compare native Core ML CPU replay to the original pose ONNX and training features."""
    import onnxruntime as ort
    from features import frame_features

    rows = np.load(crops, mmap_mode="r", allow_pickle=False)
    if rows.dtype != np.float32 or rows.ndim != 4 or rows.shape[1:] != (3, 256, 192) or not len(rows):
        raise ValueError("Parity crops must be a nonempty float32 [N,3,256,192] .npy file")
    model = ct.models.MLModel(str(package), compute_units=ct.ComputeUnit.CPU_ONLY)
    reference = ort.InferenceSession(str(pose), providers=["CPUExecutionProvider"])
    history = np.zeros((31, 51), dtype=np.float32)
    expected_history = history.copy()
    for image in rows:
        crop = np.ascontiguousarray(image[None])
        if not np.isfinite(crop).all():
            raise ValueError("Parity crop contains non-finite pixels")
        x, y = reference.run(["simcc_x", "simcc_y"], {"input": crop})
        points = np.stack((x.argmax(-1) / 384, y.argmax(-1) / 512, (x.max(-1) + y.max(-1)) / 2), axis=-1)[0]
        feed = {"crop": crop}
        if weights is not None:
            feed["history"] = history
        output = model.predict(feed)
        np.testing.assert_allclose(output["keypoints"], points, atol=1e-4, rtol=1e-4)
        if weights is not None:
            row, visible = frame_features(points, manifest["required_joints"])
            window = np.concatenate((expected_history, row[None]), axis=0)
            w1, b1, w2, b2 = weights
            hidden = np.maximum(window.reshape(1, -1) @ w1 + b1, 0)
            logits = (hidden @ w2 + b2).ravel()
            probability = 1 / (1 + np.exp(-np.clip(logits, -80, 80)))
            np.testing.assert_allclose(output["error_probability"], probability, atol=1e-4, rtol=1e-4)
            np.testing.assert_array_equal(output["observable"], [visible])
            expected_history = window[1:]
            history = output["next_history"]
            np.testing.assert_allclose(history, expected_history, atol=1e-4, rtol=1e-4)
    print(f"Native Core ML CPU replay matched the original model on {len(rows)} consecutive crops")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--pose", required=True, type=Path)
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument("--head", type=Path, help="Trained temporal head JSON")
    mode.add_argument("--pose-only", action="store_true", help="Export only the genuine 17-point RTMPose model")
    p.add_argument("--output", required=True, type=Path, help="A new .mlpackage path, e.g. FormCoach.mlpackage")
    p.add_argument("--apple-verify-crops", type=Path, help="On macOS, compare native Core ML with ORT on a continuous normalized RGB crop sequence (.npy)")
    p.add_argument("--release-approval", type=Path, help="For reviewed learned cues, verify independent held-out reports and reviewer approval (see RELEASE.md)")
    args = p.parse_args()
    if args.output.suffix != ".mlpackage":
        p.error("output must end in .mlpackage")
    if hashlib.sha256(args.pose.read_bytes()).hexdigest() != POSE_SHA256:
        p.error("pose file is not the supported repository RTMPose-t model")
    if args.apple_verify_crops and platform.system() != "Darwin":
        p.error("--apple-verify-crops needs native Core ML on macOS")
    if args.release_approval and args.pose_only:
        p.error("--release-approval requires a trained correction head")
    graph = onnx.load(args.pose).graph
    sidecar = None if args.pose_only else args.output.with_name("FormCoachModel.json")
    if args.output.exists() or (sidecar and sidecar.exists()):
        p.error("choose a new output directory for the model and its binding sidecar")
    manifest = weights = None
    if args.pose_only:
        metadata = {"pose_sha256": POSE_SHA256, "preprocessing": PREPROCESSING}
        program = pose_program(graph)
    else:
        manifest, weights = read_head(args.head)
        metadata = {k: manifest[k] for k in ("model_id", "pose_sha256", "exercise", "view", "criterion", "preprocessing")}
        metadata.update({k: manifest[k] for k in ("detector_sha256", "detector_preprocessing", "detector_selection") if k in manifest})
        if args.release_approval:
            digest = approve(args.release_approval, manifest)
            metadata["release_approval_sha256"] = manifest["release_approval_sha256"] = digest
            manifest["validated_for_cues"] = True
        metadata["validated_for_cues"] = str(manifest["validated_for_cues"]).lower()
        sidecar_bytes = (json.dumps(manifest, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
        metadata["cue_manifest_sha256"] = hashlib.sha256(sidecar_bytes).hexdigest()
        program = combined_program(graph, manifest, weights)
    # Preserve FP32 for both the image network and SimCC decoding until device parity is measured.
    model = ct.convert(program, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS17,
                       compute_precision=ct.precision.FLOAT32, skip_model_load=True)
    model.user_defined_metadata.update(metadata)
    model.short_description = "RTMPose-t, COCO-17, 256×192. " + ("2D pose." if args.pose_only else "2D pose and temporal exercise assessment.")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.output.parent) as stage:
        package = Path(stage) / args.output.name
        model.save(str(package))
        if args.apple_verify_crops:
            check_native(package, args.pose, args.apple_verify_crops, manifest, weights)
        if sidecar:
            info = Path(stage) / sidecar.name
            info.write_bytes(sidecar_bytes)
        package.rename(args.output)
        if sidecar:
            info.rename(sidecar)
    print(f"Exported {args.output}")
    if sidecar:
        print(f"Bound to {sidecar}; validated_for_cues={manifest['validated_for_cues']}")


if __name__ == "__main__":
    main()
