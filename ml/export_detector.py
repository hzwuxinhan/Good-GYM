"""Export the pinned YOLOX-nano backbone and decoded candidates for the iPhone."""

import argparse
import hashlib
import platform
import tempfile
from pathlib import Path

import coremltools as ct
from coremltools.converters.mil import Builder as mb
import numpy as np
import onnx
from onnx import helper, numpy_helper

from detector import DETECTOR_SHA256, PREPROCESSING, SELECTION, select_candidates
from export_coreml import convert_node


def focus(image):
    # Equivalent to reshaping into parity axes and transposing [0,5,3,1,2,4]
    # as in the pinned ONNX, while keeping every MIL tensor at rank 4 or below.
    tiles = [
        mb.slice_by_index(
            x=image, begin=[0, 0, row, column], end=[1, 3, 416, 416],
            stride=[1, 1, 2, 2]
        )
        for column in (0, 1) for row in (0, 1)
    ]
    return mb.concat(values=tiles, axis=1)


def detector_node(node, values):
    x = values[node.input[0]]
    if node.op_type == "Resize":
        return mb.upsample_nearest_neighbor(x=x, scale_factor_height=2, scale_factor_width=2)
    if node.op_type == "Slice":
        starts, ends, axes, steps = [values[i].flatten() for i in node.input[1:]]
        begin, end, stride = [0] * len(x.shape), list(x.shape), [1] * len(x.shape)
        for start, stop, axis, step in zip(starts, ends, axes, steps, strict=True):
            begin[axis] = int(start)
            end[axis] = min(int(stop), x.shape[axis])
            stride[axis] = int(step)
        return mb.slice_by_index(x=x, begin=begin, end=end, stride=stride)
    if node.op_type == "Exp":
        return mb.exp(x=x)
    if node.op_type == "Sub":
        return mb.sub(x=x, y=values[node.input[1]])
    if node.op_type == "Gather":
        attrs = {a.name: helper.get_attribute_value(a) for a in node.attribute}
        indices = values[node.input[1]].astype(np.int32)
        return mb.gather(x=x, indices=indices, axis=attrs["axis"])
    return convert_node(node, values)


def export_model(graph):
    @mb.program(input_specs=[mb.TensorSpec(shape=(1, 3, 416, 416))], opset_version=ct.target.iOS17)
    def main(image):
        values = {i.name: numpy_helper.to_array(i) for i in graph.initializer}
        values["689"] = focus(image)
        # 1489 and 1491 are the last class-independent xyxy coordinates and all
        # post-sigmoid class*objectness scores in this exact, SHA-pinned graph.
        for node in graph.node[3:]:
            values[node.output[0]] = detector_node(node, values)
            if node.output[0] == "1491":
                break
        return (
            mb.squeeze(x=values["1489"], axes=[0], name="boxes"),
            mb.squeeze(x=values["1491"], axes=[0], name="scores"),
        )

    model = ct.convert(
        main, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS17,
        compute_precision=ct.precision.FLOAT32, skip_model_load=True
    )
    model.user_defined_metadata.update(
        {"detector_sha256": DETECTOR_SHA256, "preprocessing": PREPROCESSING, "selection": SELECTION}
    )
    model.short_description = "YOLOX-nano. Decoded 416-pixel xyxy boxes and class scores before NMS."
    return model


def candidate_reference(model):
    """Expose the corresponding original ONNX tensors without changing its weights."""
    model.graph.output.extend([
        helper.make_tensor_value_info("1489", onnx.TensorProto.FLOAT, [1, 3549, 4]),
        helper.make_tensor_value_info("1491", onnx.TensorProto.FLOAT, [1, 3549, 80]),
    ])
    return model.SerializeToString()


def check_apple(package, onnx_model, image_paths):
    import cv2
    import onnxruntime as ort
    from detector import letterbox

    model = ct.models.MLModel(str(package), compute_units=ct.ComputeUnit.CPU_ONLY)
    reference = ort.InferenceSession(candidate_reference(onnx_model), providers=["CPUExecutionProvider"])
    for path in image_paths:
        image = cv2.imread(str(path))
        if image is None:
            raise ValueError(f"Cannot read {path}")
        tensor, _ = letterbox(image)
        boxes, scores, dets, labels = reference.run(["1489", "1491", "dets", "labels"], {"input": tensor})
        prediction = model.predict({"image": tensor})
        np.testing.assert_allclose(prediction["boxes"], boxes[0], atol=0.025, rtol=0.00015)
        np.testing.assert_allclose(prediction["scores"], scores[0], atol=0.00005, rtol=0.00015)
        expected = dets[0, (labels[0] == 0) & (dets[0, :, 4] > 0.3), :4]
        selected = select_candidates(prediction["boxes"], prediction["scores"])
        np.testing.assert_allclose(selected, expected, atol=0.025, rtol=0.00015)
        print(f"{path}: matched {len(expected)} person boxes")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--detector", required=True, type=Path)
    p.add_argument("--output", required=True, type=Path)
    p.add_argument("--apple-verify-images", nargs="+", type=Path)
    args = p.parse_args()
    if hashlib.sha256(args.detector.read_bytes()).hexdigest() != DETECTOR_SHA256:
        p.error("unsupported detector weights")
    if args.output.suffix != ".mlpackage" or args.output.exists():
        p.error("choose a new .mlpackage output path")
    if args.apple_verify_images and platform.system() != "Darwin":
        p.error("--apple-verify-images needs macOS Core ML")
    graph_model = onnx.load(args.detector)
    model = export_model(graph_model.graph)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.output.parent) as stage:
        package = Path(stage) / args.output.name
        model.save(str(package))
        if args.apple_verify_images:
            check_apple(package, graph_model, args.apple_verify_images)
        package.rename(args.output)


if __name__ == "__main__":
    main()
