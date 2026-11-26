"""One-to-one evaluation of correction and confirmation start times in reviewed windows."""

import argparse
import csv
import json
import math
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from features import file_hash
from prepare_qevd import CUE_KINDS, REVIEW_KINDS

SCOPE = ("exercise", "view", "criterion")
PARTITIONS = {"train", "validation", "test"}


@dataclass(frozen=True)
class Window:
    id: str
    start: float
    end: float
    visible: float | None


def number(row, field):
    t = float(row[field])
    if not math.isfinite(t) or t < 0:
        raise ValueError(f"Invalid {field}: {row[field]}")
    return t


def interval(row, prefix):
    start, end = (number(row, prefix + s) for s in ("_start_s", "_end_s"))
    if start >= end:
        raise ValueError(f"Empty {prefix} interval for {row.get('event_id')}")
    return start, end


def merge(ranges):
    merged = []
    for a, b in sorted(ranges):
        if merged and a <= merged[-1][1]:
            merged[-1] = (merged[-1][0], max(b, merged[-1][1]))
        else:
            merged.append((a, b))
    return merged


def read_csv(path):
    with path.open(encoding="utf-8-sig", newline="") as f:
        return list(csv.DictReader(f))


def reference(rows, scope, partition):
    windows = defaultdict(list)
    coverage = defaultdict(list)
    people = {}
    videos = {}
    ids = set()
    for row in rows:
        if row["kind"] == "unreviewed":
            continue
        kind = row["kind"]
        if kind not in REVIEW_KINDS or not row["reviewer"].strip():
            raise ValueError("Every mapped span needs a known kind and reviewer")
        video, person, split = (
            row["video_file"],
            row["person_id"].strip(),
            row["partition"],
        )
        if not person or not video or split not in PARTITIONS:
            raise ValueError(f"Missing identity, video or data partition: {video}")
        if people.setdefault(person, split) != split or videos.setdefault(
            video, (person, split)
        ) != (person, split):
            raise ValueError(f"Conflicting identity or partition for {video}, {person}")
        if split != partition or any(row[k] != scope[k] for k in SCOPE):
            continue
        key = (video, row["event_id"])
        if not key[1] or key in ids:
            raise ValueError(f"Duplicate/empty event ID: {key}")
        ids.add(key)
        coverage[video].append(interval(row, "review"))
        if kind in CUE_KINDS:
            a, b = interval(row, "window")
            visible = number(row, "visible_onset_s") if row["visible_onset_s"] else None
            if visible is not None and visible > a:
                raise ValueError(f"Allowed cue window precedes visible evidence: {key}")
            windows[video, kind].append(Window(key[1], a, b, visible))
    coverage = {video: merge(ranges) for video, ranges in coverage.items()}
    if not coverage:
        raise ValueError("No reviewed coverage for this head and partition")
    for (video, _), ws in windows.items():
        for w in ws:
            if not any(a <= w.start and w.end <= b for a, b in coverage[video]):
                raise ValueError(f"Window crosses an unreviewed gap: {video} {w.id}")
    return coverage, windows, sorted({videos[v][0] for v in coverage})


def match(windows, observations):
    """Earliest-deadline matching maximizes hits for timestamps in overlapping intervals."""
    windows = sorted(windows, key=lambda w: (w.end, w.start, w.id))
    matched = set()
    hits = []
    extras = []
    for time in sorted(observations):
        containing = [w for w in windows if w.start <= time < w.end]
        first = next((w for w in containing if w.id not in matched), None)
        if first is not None:
            matched.add(first.id)
            hits.append((first, time))
        else:
            extras.append((time, "duplicate" if containing else "outside_window"))
    return hits, extras


def evaluate(labels, observed, head, partition, basis):
    config = json.loads(head.read_text())
    model_id = file_hash(head)
    scope = {k: config[k] for k in SCOPE}
    coverage, windows, people = reference(read_csv(labels), scope, partition)
    observed_rows = read_csv(observed)
    times = defaultdict(list)
    unknown = 0
    prediction_ids = set()
    for row in observed_rows:
        if row["model_id"] != model_id or any(row[k] != scope[k] for k in SCOPE):
            raise ValueError(
                "Observed model ID or target scope differs from the supplied head"
            )
        if row["observed_at"] != basis:
            raise ValueError(
                "Visual decisions and actual audio starts must be evaluated separately"
            )
        video, kind = row["video_file"], row["kind"]
        if kind not in CUE_KINDS:
            raise ValueError(f"Invalid observed cue kind: {kind}")
        identity = (video, row["cue_id"])
        if not identity[1] or identity in prediction_ids:
            raise ValueError(f"Duplicate or missing observed cue ID: {identity}")
        prediction_ids.add(identity)
        ts = number(row, "cue_s")
        if not any(a <= ts < b for a, b in coverage.get(video, ())):
            unknown += 1
            continue
        times[video, kind].append(ts)
    cases = {}
    details = []
    for kind in sorted(CUE_KINDS):
        refs = hits_n = duplicates = outside = 0
        outside_reasons = {"early": 0, "late": 0, "no_same_kind_event": 0}
        delays = []
        for video in sorted(coverage):
            ws = windows[video, kind]
            hits, extras = match(ws, times[video, kind])
            ids = {w.id for w, _ in hits}
            refs += len(ws)
            hits_n += len(hits)
            for w, t in hits:
                if w.visible is not None:
                    delays.append(t - w.visible)
                details.append(
                    {
                        "video_file": video,
                        "kind": kind,
                        "event_id": w.id,
                        "status": "hit",
                        "cue_s": t,
                        "delay_from_window_start_s": t - w.start,
                    }
                )
            for w in ws:
                if w.id not in ids:
                    details.append(
                        {
                            "video_file": video,
                            "kind": kind,
                            "event_id": w.id,
                            "status": "missed",
                        }
                    )
            for t, status in extras:
                duplicates += status == "duplicate"
                outside += status == "outside_window"
                detail = {
                    "video_file": video,
                    "kind": kind,
                    "status": status,
                    "cue_s": t,
                }
                if status == "outside_window":
                    reason = "no_same_kind_event"
                    if ws:
                        nearest = min(
                            ws,
                            key=lambda w: (
                                min(abs(t - w.start), abs(t - w.end)),
                                w.end,
                                w.id,
                            ),
                        )
                        reason = "early" if t < nearest.start else "late"
                        boundary = nearest.start if reason == "early" else nearest.end
                        detail.update(
                            nearest_event_id=nearest.id, signed_gap_s=t - boundary
                        )
                    detail["relative_to_nearest_window"] = reason
                    outside_reasons[reason] += 1
                details.append(detail)
        cases[kind] = {
            "references": refs,
            "hits": hits_n,
            "missed": refs - hits_n,
            "duplicate": duplicates,
            "outside_window": outside,
            "outside_by_nearest_window": outside_reasons,
            "with_visible_delay": len(delays),
            "median_delay_from_visible_s": float(np.median(delays)) if delays else None,
            "p95_delay_from_visible_s": float(np.percentile(delays, 95))
            if delays
            else None,
        }
    n_ref = sum(c["references"] for c in cases.values())
    n_obs = sum(
        c["hits"] + c["duplicate"] + c["outside_window"] for c in cases.values()
    )
    return {
        "schema_version": 1,
        "role": "cue_timing_evaluation",
        "model_id": model_id,
        "scope": scope,
        "partition": partition,
        "observed_at": basis,
        "people": people,
        "reference_count": n_ref,
        "observed_count": n_obs,
        "unreviewed_observations": unknown,
        "cases": cases,
        "events": details,
        "reference_sha256": file_hash(labels),
        "observed_sha256": file_hash(observed),
    }


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    for arg in ("reviewed", "observed", "head", "out"):
        p.add_argument("--" + arg, type=Path, required=True)
    p.add_argument("--partition", choices=sorted(PARTITIONS), required=True)
    p.add_argument("--observed-at", choices=["decision", "audio_start"], required=True)
    args = p.parse_args()
    report = evaluate(
        args.reviewed, args.observed, args.head, args.partition, args.observed_at
    )
    with args.out.open("x", encoding="utf-8") as dst:
        json.dump(report, dst, allow_nan=False, indent=2)
        dst.write("\n")
    print(
        f"{report['reference_count']} reviewed opportunities, {report['observed_count']} observed cues in reviewed time."
    )
