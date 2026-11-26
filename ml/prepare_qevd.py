"""Assemble a human-review sheet from the original QEVD FIT-COACH long-range data."""

import argparse
import csv
import itertools
import json
from pathlib import Path

import numpy as np

CUE_KINDS = {"correction", "confirmation"}
REVIEW_KINDS = CUE_KINDS | {
    "instruction",
    "count",
    "encouragement",
    "transition",
    "silence",
}
FIELDS = (
    "video_file",
    "event_id",
    "frame_first",
    "frame_last",
    "source_start_s",
    "source_end_s",
    "source_feedback_s",
    "source_text",
    "source_transition",
    "person_id",
    "partition",
    "reviewer",
    "exercise",
    "view",
    "criterion",
    "kind",
    "review_start_s",
    "review_end_s",
    "window_start_s",
    "window_end_s",
    "visible_onset_s",
)


def source_path(root, relative):
    path = Path(relative)
    if path.is_absolute() or ".." in path.parts:
        raise ValueError(f"Expected relative path within the dataset: {relative}")
    return root / path


def review_rows(record, root):
    video = record["long_range_video_file"]
    source_path(root, video)
    stamps = np.load(source_path(root, record["video_timestamps"]), allow_pickle=False)
    if (
        stamps.ndim != 1
        or len(stamps) < 2
        or not np.isfinite(stamps).all()
        or np.any(stamps[1:] <= stamps[:-1])
    ):
        raise ValueError(f"Expected increasing per-frame timestamps for {video}")
    # Official FitCoach src/utils.py scales the frame clock from ns to s and adds 8 h
    # to align with the JSON feedback clock. Preserve frame-relative precision.
    frame_s = (stamps.astype(np.float64) - float(stamps[0])) / 1e9
    frame_zero = float(stamps[0]) / 1e9 + 28800.0
    dense = record["feedbacks"]
    if len(dense) != len(stamps) or not all(isinstance(x, str) for x in dense):
        raise ValueError(f"Expected one feedback string for every frame in {video}")
    spoken = np.asarray(record["feedback_timestamps"], dtype=np.float64)
    transitions = record["is_transition"]
    groups = [(text, len(list(group))) for text, group in itertools.groupby(dense)]
    count = sum(bool(text.strip()) for text, _ in groups)
    if spoken.shape != (count,) or len(transitions) != count:
        raise ValueError(
            f"Expected a timestamp and transition flag per nonempty speech span in {video}"
        )
    if any(t not in (False, True, 0, 1) for t in transitions):
        raise ValueError(f"Invalid transition flags for {video}")
    spoken -= frame_zero
    duration = float(frame_s[-1] + (frame_s[-1] - frame_s[-2]))
    if (
        not np.isfinite(spoken).all()
        or np.any(np.diff(spoken) < 0)
        or np.any((spoken < 0) | (spoken > duration))
    ):
        raise ValueError(
            f"Feedback clock outside video timeline for {video}; check archive and nanosecond units"
        )
    start = cue = 0
    for index, (text, length) in enumerate(groups):
        stop = start + length
        a = float(frame_s[start])
        b = float(frame_s[stop]) if stop < len(frame_s) else duration
        row = {k: "" for k in FIELDS}
        row.update(
            video_file=video,
            event_id=f"{video}#span-{index}",
            frame_first=start,
            frame_last=stop - 1,
            source_start_s=a,
            source_end_s=b,
            source_text=text,
            source_transition="",
            kind="unreviewed",
            review_start_s=a,
            review_end_s=b,
        )
        if text.strip():
            row.update(
                source_feedback_s=float(spoken[cue]),
                source_transition=int(transitions[cue]),
            )
            cue += 1
        yield row
        start = stop


def prepare(root, out):
    with (root / "feedbacks_long_range.json").open(encoding="utf-8") as src:
        records = json.load(src)
    if not isinstance(records, list) or not records:
        raise ValueError("Expected nonempty official long-range record array")
    rows = []
    seen = set()
    for record in records:
        video = record["long_range_video_file"]
        if video in seen:
            raise ValueError(f"Duplicate long video: {video}")
        seen.add(video)
        rows.extend(review_rows(record, root))
    with out.open("x", encoding="utf-8", newline="") as dst:
        writer = csv.DictWriter(dst, fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(rows)
    print(
        f"{len(seen)} recordings, {len(rows)} contiguous feedback/silent spans; human mapping pending."
    )


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument(
        "--root",
        type=Path,
        required=True,
        help="Extracted QEVD directory containing feedbacks_long_range.json",
    )
    p.add_argument(
        "--out",
        type=Path,
        required=True,
        help="New CSV file; review work will never be overwritten",
    )
    args = p.parse_args()
    prepare(args.root, args.out)
