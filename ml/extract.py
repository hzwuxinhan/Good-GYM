"""Cache real single-person RTMPose-t predictions with the same crop used by the phone."""

import argparse
import csv
import tempfile
from pathlib import Path

import av
import cv2
import numpy as np
import onnxruntime as ort
from features import HZ, PREPROCESS, cache_path, file_hash
from detector import PREPROCESSING, SELECTION, detect_people

ROOT = Path(__file__).resolve().parents[1]
POSE = next((ROOT / "models").glob("rtmpose-t_*.onnx"))
DETECTOR = next((ROOT / "models").glob("yolox_nano*.onnx"))


def crop_person(rgb, box):
    x1, y1, x2, y2 = box[:4]
    width = max(x2 - x1, (y2 - y1) * 192 / 256) * 1.25
    if not np.isfinite(width) or width <= 0:
        raise ValueError("Invalid person box")
    height = width * 256 / 192
    left, top = (x1 + x2 - width) / 2, (y1 + y2 - height) / 2
    affine = np.array(
        [[192 / width, 0, -left * 192 / width], [0, 256 / height, -top * 256 / height]],
        dtype=np.float32,
    )
    crop = cv2.warpAffine(rgb, affine, (192, 256), flags=cv2.INTER_LINEAR)
    mean = np.array([123.675, 116.28, 103.53], np.float32)
    std = np.array([58.395, 57.12, 57.375], np.float32)
    tensor = ((crop - mean) / std).transpose(2, 0, 1)[None]
    return np.ascontiguousarray(tensor), np.asarray(
        [left, top, width, height], np.float32
    )


def extract(video, dest, pose, detector, pose_sha, det_sha):
    pts, points, boxes, tracked = [], [], [], []
    next_due = 0.0
    with av.open(str(video)) as reader:
        first = None
        for frame in reader.decode(video=0):
            if frame.pts is None:
                raise ValueError(f"Missing video presentation timestamp in {video}")
            ts = float(frame.pts * frame.time_base)
            if first is None:
                first = ts
            ts -= first
            if ts + 1e-7 < next_due:
                continue
            next_due = (np.floor((ts + 1e-7) * HZ) + 1) / HZ
            rgb = frame.to_ndarray(format="rgb24")
            det = detect_people(detector, np.ascontiguousarray(rgb[:, :, ::-1]))
            has_person = len(det) == 1
            if has_person:
                crop, box = crop_person(rgb, det[0])
                x, y = pose.run(
                    ["simcc_x", "simcc_y"], {pose.get_inputs()[0].name: crop}
                )
                score = (x[0].max(-1) + y[0].max(-1)) * 0.5
                joints = np.stack(
                    (x[0].argmax(-1) / 384, y[0].argmax(-1) / 512, score), -1
                )
            else:
                joints = np.zeros((17, 3))
                box = np.zeros(4)
            pts.append(ts)
            points.append(joints)
            boxes.append(box)
            tracked.append(has_person)
    if not pts:
        raise ValueError(f"Empty video {video}")
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=dest.parent, suffix=".npz", delete=False) as f:
        temp = Path(f.name)
    try:
        np.savez_compressed(
            temp,
            seconds=np.asarray(pts),
            points=np.asarray(points, np.float32),
            crop_xywh=np.asarray(boxes, np.float32),
            tracked=np.asarray(tracked),
            pose_sha256=pose_sha,
            detector_sha256=det_sha,
            detector_preprocessing=PREPROCESSING,
            detector_selection=SELECTION,
            video_sha256=file_hash(video),
            preprocess=PREPROCESS,
        )
        temp.replace(dest)
    finally:
        temp.unlink(missing_ok=True)
    return len(pts), sum(tracked)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--labels", type=Path, required=True)
    p.add_argument("--videos", type=Path, required=True)
    p.add_argument("--cache", type=Path, required=True)
    p.add_argument("--pose", type=Path, default=POSE)
    p.add_argument("--detector", type=Path, default=DETECTOR)
    args = p.parse_args()
    cv2.setNumThreads(1)
    options = ort.SessionOptions()
    options.intra_op_num_threads = 2
    pose = ort.InferenceSession(
        str(args.pose), options, providers=["CPUExecutionProvider"]
    )
    detector = ort.InferenceSession(
        str(args.detector), options, providers=["CPUExecutionProvider"]
    )
    pose_sha, det_sha = file_hash(args.pose), file_hash(args.detector)
    with args.labels.open(encoding="utf-8-sig", newline="") as src:
        names = sorted({row["video_file"] for row in csv.DictReader(src)})
    for name in names:
        dest = cache_path(args.cache, name)
        video = args.videos / name
        if dest.exists():
            with np.load(dest, allow_pickle=False) as old:
                if (
                    old["preprocess"] == PREPROCESS
                    and old["pose_sha256"] == pose_sha
                    and old["detector_sha256"] == det_sha
                    and old.get("detector_preprocessing") == PREPROCESSING
                    and old.get("detector_selection") == SELECTION
                    and old["video_sha256"] == file_hash(video)
                ):
                    print(f"{name}: reusing matching cache", flush=True)
                    continue
        count, visible = extract(video, dest, pose, detector, pose_sha, det_sha)
        print(f"{name}: {visible}/{count} samples with one subject", flush=True)


if __name__ == "__main__":
    main()
