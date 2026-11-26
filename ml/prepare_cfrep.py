"""Adapt the original CFRep judge labels; no derived class or synthetic frame labels."""

import argparse
import csv
import itertools
import json
import re
import subprocess
from pathlib import Path

from features import FIELDS


def frame_times(video):
    command = [
        "ffprobe",
        "-v",
        "error",
        "-select_streams",
        "v:0",
        "-show_entries",
        "frame=best_effort_timestamp_time",
        "-of",
        "json",
        str(video),
    ]
    frames = json.loads(subprocess.check_output(command))["frames"]
    times = [float(f["best_effort_timestamp_time"]) for f in frames]
    if len(times) < 2 or any(b <= a for a, b in itertools.pairwise(times)):
        raise ValueError(f"Missing or nonmonotonic frame times for {video}")
    return [t - times[0] for t in times] + [2 * times[-1] - times[-2] - times[0]]


def prepare(root, out):
    with (root / "video_config.csv").open(newline="", encoding="utf-8-sig") as src:
        videos = {r["video_path"]: r["binary_label"] for r in csv.DictReader(src)}
    rows = []
    for name, binary in sorted(videos.items()):
        # The published m32 identifier is ambiguous. Never treat it as another person.
        match = re.fullmatch(r"squat_side_([mw][1-4])_\d+_\d+\.mp4", name)
        if not match:
            continue
        video = root / name
        source = root / "json_keypoints/squat" / video.stem
        (annotations_file,) = source.glob("*_rtmpose-l_*.json")
        raw = json.loads(annotations_file.read_text())
        annotations = [a for a in raw["annotations"] if a["label"] in {"rep", "no-rep"}]
        observed = "".join("1" if a["label"] == "rep" else "0" for a in annotations)
        if observed != binary or observed != raw["binary_label"]:
            raise ValueError(
                f"Judge sequence and annotated segments disagree for {name}"
            )
        times = frame_times(video)
        if len(times) - 1 != raw["metadata"]["total_frames"]:
            raise ValueError(f"Video frames do not match annotations: {name}")
        for i, a in enumerate(annotations):
            start, end = a["start"], a["end"]
            # A few source boundaries overlap. Leave those frames outside either bag.
            if i:
                start = max(start, annotations[i - 1]["end"] + 1)
            if i + 1 < len(annotations):
                end = min(end, annotations[i + 1]["start"] - 1)
            if not 0 <= start <= end < len(times) - 1:
                raise ValueError(f"Invalid frames {name} rep {i + 1}")
            rows.append(
                (
                    name,
                    match[1],
                    video.stem,
                    "bodyweight_squat",
                    "side",
                    i + 1,
                    times[start],
                    times[end + 1],
                    "competition_no_rep",
                    "absent" if a["label"] == "rep" else "present",
                    "",
                    "",
                    "",
                )
            )
    if not rows:
        raise ValueError("No matching side-view air squat clips in CFRep")
    with out.open("w", newline="") as dst:
        writer = csv.writer(dst)
        writer.writerow(FIELDS)
        writer.writerows(rows)
    print(f"{len(rows)} repetitions, {len({r[1] for r in rows})} subjects")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument(
        "--root", type=Path, required=True, help="Directory containing video_config.csv"
    )
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    prepare(args.root, args.out)
