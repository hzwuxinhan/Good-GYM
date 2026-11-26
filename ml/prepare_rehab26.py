"""Import the REHAB26 author's repetition-level squat annotations into the coach CSV."""

import argparse
import csv
import re
from collections import Counter
from pathlib import Path

from features import FIELDS


def read_rows(path):
    with path.open(encoding="utf-8-sig", newline="") as src:
        sample = src.read(4096)
        src.seek(0)
        reader = csv.DictReader(
            src, dialect=csv.Sniffer().sniff(sample, delimiters=";,\t")
        )
        return [
            {key.strip(): value.strip() for key, value in r.items()} for r in reader
        ]


def import_squats(source, video_root, out, max_front_angle, confirmed_code=None):
    if not 0 <= max_front_angle < 45:
        raise ValueError("max-front-angle must be in [0, 45)")
    errors = {
        r["error_code"]: r["error_description"]
        for r in read_rows(source / "Error_types.csv")
        if r["exercise_id"] == "6"
    }
    candidates = [
        code
        for code, description in errors.items()
        if re.search(
            r"\bvalgus\b|\bknees?\b.*\b(inward[s]?|inwards|medial(?:ly)?|toward[s]? each other)\b",
            description,
            re.IGNORECASE,
        )
    ]
    if confirmed_code is not None:
        if confirmed_code not in errors:
            raise ValueError(
                f"Confirmed code absent from published squat dictionary: {errors}"
            )
        candidates = [confirmed_code]
    if len(candidates) != 1:
        raise ValueError(
            f"Expected one knee-inward error in squat dictionary; review actual codes {errors} and pass --confirmed-knee-inward-code"
        )
    (code,) = candidates
    segments = read_rows(source / "Segmentation.csv")
    files = {}
    for path in video_root.rglob("*.mp4"):
        if path.name in files:
            raise ValueError(f"Duplicate video filename {path.name} under {video_root}")
        files[path.name] = path.relative_to(video_root).as_posix()
    collected = []
    for r in segments:
        if r["exercise_id"] != "6":
            continue
        score = int(r["correctness_score"])
        found = {
            v.strip()
            for v in (r["error_description"] + "," + r["additional_errors"]).split(",")
            if v.strip()
        }
        if not found <= errors.keys() or score not in (1, 5) or (score == 1 and found):
            raise ValueError(f"Inconsistent squat annotation {r}")
        if code in found:
            judgement = "present"
        elif score == 1:
            judgement = "absent"
        else:
            # Other errors do not certify that the target was reviewed and absent.
            continue
        orientation = float(r["person_orientation"])
        first, last = int(r["first_frame"]), int(r["last_frame"])
        if not 0 <= first <= last or not 0 <= orientation <= 90:
            raise ValueError(f"Invalid segment {r}")
        for camera, azimuth in enumerate((0, 45, 90), start=1):
            if abs(azimuth - orientation) > max_front_angle:
                continue
            name = f"{r['video_id']}_cam{camera}.mp4"
            if name not in files:
                raise FileNotFoundError(
                    f"{name} missing under {video_root}; extract videos.zip first"
                )
            rep = f"orientation-{orientation:g}-rep-{r['repetition_number']}"
            collected.append(
                (
                    files[name],
                    r["person"],
                    r["video_id"],
                    "bodyweight_squat",
                    "front",
                    rep,
                    first / 30,
                    (last + 1) / 30,
                    "knee_moves_inward",
                    judgement,
                    "",
                    "",
                    "",
                )
            )
    if {r[9] for r in collected} != {"present", "absent"}:
        raise ValueError("Need both present/absent front-view labels")
    with out.open("w", newline="") as dst:
        writer = csv.writer(dst)
        writer.writerow(FIELDS)
        writer.writerows(collected)
    print(
        f"Code {code}: {errors[code]}; extracted labelled camera observations {dict(Counter(r[9] for r in collected))}"
    )
    print("People:", ", ".join(sorted({r[1] for r in collected})))


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument(
        "--source",
        type=Path,
        required=True,
        help="Folder with original Segmentation.csv and Error_types.csv",
    )
    p.add_argument("--videos", type=Path, required=True, help="Extracted videos root")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--max-front-angle", type=float, default=10)
    p.add_argument(
        "--confirmed-knee-inward-code",
        help="Exact published squat code, after checking its description in Error_types.csv",
    )
    args = p.parse_args()
    import_squats(
        args.source,
        args.videos,
        args.out,
        args.max_front_angle,
        args.confirmed_knee_inward_code,
    )
