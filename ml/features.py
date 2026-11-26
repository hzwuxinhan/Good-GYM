"""Versioned features shared by extraction, offline replay and the Core ML graph."""

import hashlib
from pathlib import Path

import numpy as np

HZ = 15
WINDOW = 32
FEATURES = 51
PREPROCESS = "rtmpose-t-rgb-coco17-192x256-mean-simcc-v1"


FIELDS = (
    "video_file",
    "person_id",
    "session_id",
    "exercise",
    "view",
    "rep",
    "rep_start_s",
    "rep_end_s",
    "criterion",
    "judgement",
    "first_visible_s",
    "recovered_s",
    "actual_cue_s",
)


def file_hash(path):
    with Path(path).open("rb") as src:
        return hashlib.file_digest(src, "sha256").hexdigest()


def frame_features(points, required):
    """COCO17 x,y in unit crop coordinates; raw mean of two SimCC peak scores."""
    points = np.asarray(points, dtype=np.float32)
    if points.shape[-2:] != (17, 3) or not np.isfinite(points).all():
        raise ValueError("Expected finite RTMPose keypoints with shape [...,17,3]")
    xy = points[..., :2] * np.array([192, 256], dtype=np.float32)
    center = xy[..., 11:13, :].mean(axis=-2)
    shoulders = xy[..., 5:7, :].mean(axis=-2)
    scale = np.linalg.norm(shoulders - center, axis=-1)
    visible = points[..., 2] >= 0.3
    anchored = visible[..., [5, 6, 11, 12]].all(axis=-1) & (scale >= 1)
    mask = visible & anchored[..., None]
    relative = (xy - center[..., None, :]) / np.maximum(scale, 1)[..., None, None]
    relative = np.clip(relative, -4, 4) * mask[..., None]
    features = np.concatenate((relative, mask[..., None]), axis=-1)
    return features.reshape(points.shape[:-2] + (FEATURES,)), mask[..., required].all(
        axis=-1
    )


def windows(timestamps, features, tracked):
    """Construct a window ending on each sample, resetting across gaps or lost subjects."""
    if not np.isfinite(timestamps).all() or np.any(np.diff(timestamps) <= 0):
        raise ValueError("Video timestamps must be finite and strictly increasing")
    result = np.zeros((len(features), WINDOW, FEATURES), dtype=np.float32)
    start = 0
    for i in range(len(features)):
        if not tracked[i] or (i and timestamps[i] - timestamps[i - 1] > 0.2):
            start = i
        if tracked[i]:
            count = min(WINDOW, i - start + 1)
            result[i, -count:] = features[i - count + 1 : i + 1]
        else:
            start = i + 1
    return result.reshape(len(result), -1)


def cache_path(root, video):
    path = Path(video)
    if path.is_absolute() or ".." in path.parts or not path.name:
        raise ValueError(f"Use relative video paths within the video root: {video}")
    return Path(root) / (path.as_posix() + ".npz")
