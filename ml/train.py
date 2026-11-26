"""Train and evaluate a small causal form head on subject-disjoint cached RTMPose data."""

import argparse
import csv
import hashlib
import json
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from features import (
    FEATURES,
    PREPROCESS,
    WINDOW,
    cache_path,
    file_hash,
    frame_features,
    windows,
)


@dataclass
class Bag:
    person: str
    video: str
    label: str
    x: np.ndarray
    positive_interval: np.ndarray | None
    seconds: np.ndarray
    onset_s: float | None


def read_bags(labels, cache, exercise, view, criterion, joints):
    with labels.open(encoding="utf-8-sig", newline="") as src:
        rows = [
            r
            for r in csv.DictReader(src)
            if (r["exercise"], r["view"], r["criterion"]) == (exercise, view, criterion)
        ]
    if not rows:
        raise ValueError("No rows for the requested exercise, view and criterion")
    bags, video_owners, pose_shas, seen = [], {}, set(), set()
    detectors = set()
    detector_fields = (
        "detector_sha256",
        "detector_preprocessing",
        "detector_selection",
    )
    for video in sorted({r["video_file"] for r in rows}):
        with np.load(cache_path(cache, video), allow_pickle=False) as data:
            if str(data["preprocess"]) != PREPROCESS:
                raise ValueError(f"Preprocessing mismatch: {video}")
            pose_shas.add(str(data["pose_sha256"]))
            if not all(k in data.files and str(data[k]) for k in detector_fields):
                raise ValueError(
                    f"Unversioned detector selection in {video}; re-run extract.py"
                )
            detectors.add(tuple(str(data[k]) for k in detector_fields))
            media_hash = str(data["video_sha256"])
            seconds, tracked = data["seconds"], data["tracked"]
            features, visible = frame_features(data["points"], joints)
        if len(seconds) != len(features) or len(seconds) != len(tracked):
            raise ValueError(f"Cache frame lengths differ: {video}")
        x = windows(seconds, features, tracked)
        for r in (r for r in rows if r["video_file"] == video):
            owner = r["person_id"].strip()
            if not owner or video_owners.setdefault(media_hash, owner) != owner:
                raise ValueError(
                    f"Missing identity or conflicting ownership for {video}"
                )
            key = (video, r["session_id"], r.get("set_id", ""), r["rep"], criterion)
            if key in seen:
                raise ValueError(f"Duplicate repetition judgement: {key}")
            seen.add(key)
            start, end = float(r["rep_start_s"]), float(r["rep_end_s"])
            label = r["judgement"]
            if (
                label not in {"absent", "present", "unobservable"}
                or not 0 <= start < end
                or not np.isfinite(end)
            ):
                raise ValueError(f"Invalid judgement or rep boundaries: {key}")
            selected = (seconds >= start) & (seconds < end) & visible & tracked
            positive = None
            onset = r.get("first_visible_s", "")
            recovery = r.get("recovered_s", "")
            if onset:
                first = float(onset)
                if label != "present" or not start <= first < end:
                    raise ValueError(f"Invalid first visible time: {key}")
                if recovery:
                    last = float(recovery)
                    if not first < last or not np.isfinite(last):
                        raise ValueError(f"Invalid recovery time: {key}")
                    positive = (seconds[selected] >= first) & (seconds[selected] < last)
                # Onset only: no duration or recovery target can be inferred.
            elif recovery:
                raise ValueError(f"Recovery with no onset: {key}")
            bags.append(
                Bag(
                    owner,
                    video,
                    label,
                    x[selected],
                    positive,
                    seconds[selected],
                    float(onset) if onset else None,
                )
            )
    if len(pose_shas) != 1:
        raise ValueError("Mixed pose weight versions; re-extract videos with one model")
    if len(detectors) != 1:
        raise ValueError(
            "Mixed detector/crop-selection versions; re-extract all videos"
        )
    return bags, pose_shas.pop(), dict(zip(detector_fields, detectors.pop()))


def sigmoid(x):
    return 1 / (1 + np.exp(-np.clip(x, -60, 60)))


def predict(x, w):
    return sigmoid((np.maximum(x @ w[0] + w[1], 0) @ w[2] + w[3]).ravel())


def optimise(train, seed, epochs):
    rng = np.random.default_rng(seed)
    n = WINDOW * FEATURES
    weights = [
        rng.normal(0, np.sqrt(2 / n), (n, 16)).astype("float32"),
        np.zeros(16, "float32"),
        rng.normal(0, 0.15, (16, 1)).astype("float32"),
        np.zeros(1, "float32"),
    ]
    first = [np.zeros_like(w) for w in weights]
    second = [np.zeros_like(w) for w in weights]
    eligible = [
        b
        for b in train
        if len(b.x)
        and b.label != "unobservable"
        and (b.positive_interval is None or b.positive_interval.any())
    ]
    class_count = {
        label: sum(b.label == label for b in eligible)
        for label in ("present", "absent")
    }
    if min(class_count.values()) == 0:
        raise ValueError("Training requires observable positive and negative examples")
    step = 0
    for _ in range(epochs):
        for idx in rng.permutation(len(eligible)):
            b = eligible[idx]
            x = b.x
            y = float(b.label == "present")
            h = np.maximum(x @ weights[0] + weights[1], 0)
            logits = (h @ weights[2] + weights[3]).ravel()
            # A weak positive anywhere in a rep supervises its max window. A reviewed
            # time interval supervises its visible interior. Reviewed negatives apply
            # throughout an observable rep. Other frames have no assigned error label.
            if y:
                use = (
                    [np.argmax(logits)]
                    if b.positive_interval is None
                    else np.flatnonzero(b.positive_interval)
                )
            else:
                use = slice(None)
            x, h, score = x[use], h[use], sigmoid(logits[use])
            delta = ((score - y) / len(score))[:, None]
            delta *= len(eligible) / (2 * class_count[b.label])
            hidden_delta = (delta @ weights[2].T) * (h > 0)
            gradients = (
                x.T @ hidden_delta,
                hidden_delta.sum(0),
                h.T @ delta,
                delta.sum(0),
            )
            step += 1
            for i, g in enumerate(gradients):
                first[i] = 0.9 * first[i] + 0.1 * g
                second[i] = 0.999 * second[i] + 0.001 * np.square(g)
                weights[i] -= (
                    0.001
                    * (first[i] / (1 - 0.9**step))
                    / (np.sqrt(second[i] / (1 - 0.999**step)) + 1e-8)
                )
    return weights


def evaluate(bags, weights, threshold):
    counts = {
        "tp": 0,
        "tn": 0,
        "fp": 0,
        "fn": 0,
        "not_visible": 0,
        "unreviewable": 0,
        "flagged_despite_unreviewable": 0,
        "positives_not_visible": 0,
    }
    for b in bags:
        if b.label == "unobservable":
            counts["unreviewable"] += 1
            if len(b.x) and predict(b.x, weights).max() >= threshold:
                counts["flagged_despite_unreviewable"] += 1
        elif not len(b.x):
            counts["not_visible"] += 1
            counts["positives_not_visible"] += int(b.label == "present")
        else:
            positive = b.label == "present"
            alerted = predict(b.x, weights).max() >= threshold
            counts[
                "tp"
                if positive and alerted
                else "fn"
                if positive
                else "fp"
                if alerted
                else "tn"
            ] += 1
    tp, fp, fn, tn = [counts[k] for k in ("tp", "fp", "fn", "tn")]

    def ratio(a, b):
        return a / b if b else None

    return {
        **counts,
        "precision": ratio(tp, tp + fp),
        "recall_visible": ratio(tp, tp + fn),
        "recall_all_reviewable": ratio(tp, tp + fn + counts["positives_not_visible"]),
        "specificity": ratio(tn, tn + fp),
        "coverage": ratio(tp + fp + tn + fn, len(bags) - counts["unreviewable"]),
    }


def evaluate_timing(bags, weights, threshold):
    """Only score actual two-sided observed intervals; empty timestamps remain unknown."""
    reviewed = [b for b in bags if b.positive_interval is not None]
    delays = []
    early = 0
    unobserved = 0
    for b in reviewed:
        if not b.positive_interval.any():
            unobserved += 1
        if not len(b.x):
            continue
        detected = predict(b.x, weights) >= threshold
        early += int(np.any(detected & (b.seconds < b.onset_s)))
        matched = np.flatnonzero(detected & b.positive_interval)
        if len(matched):
            delays.append(float(b.seconds[matched[0]] - b.onset_s))
    return {
        "annotated_intervals": len(reviewed),
        "no_observable_frame_in_interval": unobserved,
        "detected_inside": len(delays),
        "missed": len(reviewed) - len(delays),
        "repetitions_flagged_before_onset": early,
        "median_detection_delay_s": float(np.median(delays)) if delays else None,
    }


def train(args):
    joints = sorted(set(args.joints))
    if not joints or not set(joints) <= set(range(17)) or args.epochs <= 0:
        raise ValueError("Specify valid COCO joint indices and positive epochs")
    bags, pose_sha, detector_info = read_bags(
        args.labels, args.cache, args.exercise, args.view, args.criterion, joints
    )
    all_people = {b.person for b in bags}
    if bool(args.validation_person) != bool(args.test_person):
        raise ValueError(
            "Provide both validation and test people, or leave both unspecified"
        )
    if args.validation_person:
        val_people, test_people = set(args.validation_person), set(args.test_person)
    else:
        ordered = (
            np.random.default_rng(args.seed).permutation(sorted(all_people)).tolist()
        )
        size = max(1, len(ordered) // 5)
        val_people, test_people = set(ordered[:size]), set(ordered[size : 2 * size])
    if not val_people or not test_people:
        raise ValueError(
            "Training, calibration and blind test require at least three distinct people"
        )
    if val_people & test_people or not (val_people | test_people) < all_people:
        raise ValueError(
            "Need disjoint, known validation/test identities and independent training identities"
        )
    split = {
        "train": all_people - val_people - test_people,
        "validation": val_people,
        "test": test_people,
    }
    sets = {k: [b for b in bags if b.person in ids] for k, ids in split.items()}
    if not {"present", "absent"} <= {b.label for b in sets["validation"] if len(b.x)}:
        raise ValueError(
            "Validation needs observable positives and negatives to calibrate a threshold"
        )
    w = optimise(sets["train"], args.seed, args.epochs)

    def selection(t):
        m = evaluate(sets["validation"], w, t)
        recall, specificity = m["recall_visible"], m["specificity"]
        return ((recall + specificity) / 2, specificity, -abs(t - 0.5))

    threshold = float(max(np.linspace(0.01, 0.99, 99), key=selection))
    head = {
        "schema_version": 1,
        "preprocess": PREPROCESS,
        "exercise": args.exercise,
        "view": args.view,
        "criterion": args.criterion,
        "required_joints": joints,
        "threshold": threshold,
        "pose_sha256": pose_sha,
        **detector_info,
        "validated_for_cues": False,
    }
    head.update({k: v.tolist() for k, v in zip(("w1", "b1", "w2", "b2"), w)})
    serialized_head = json.dumps(head, allow_nan=False).encode("utf-8")
    report = {
        "head_sha256": hashlib.sha256(serialized_head).hexdigest(),
        "criterion": args.criterion,
        "exercise": args.exercise,
        "view": args.view,
        "pose_sha256": pose_sha,
        **detector_info,
        "labels_sha256": file_hash(args.labels),
        "seed": args.seed,
        "epochs": args.epochs,
        "label_counts": {k: dict(Counter(b.label for b in v)) for k, v in sets.items()},
        "split": {k: sorted(s) for k, s in split.items()},
        "threshold": threshold,
        "metric_unit": "one reviewed repetition, peak score when at least one frame passes the joint gate",
        "results": {k: evaluate(sets[k], w, threshold) for k in sets},
        "visual_timing": {k: evaluate_timing(sets[k], w, threshold) for k in sets},
    }
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "head.json").write_bytes(serialized_head)
    (args.out / "report.json").write_text(
        json.dumps(report, indent=2, allow_nan=False) + "\n"
    )
    print(json.dumps(report, indent=2, allow_nan=False))


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    for key in ("labels", "cache", "out"):
        p.add_argument("--" + key, type=Path, required=True)
    for key in ("exercise", "view", "criterion"):
        p.add_argument("--" + key, required=True)
    p.add_argument("--validation-person", nargs="+")
    p.add_argument("--test-person", nargs="+")
    p.add_argument("--joints", nargs="+", type=int, required=True)
    p.add_argument("--epochs", type=int, default=20)
    p.add_argument("--seed", type=int, default=73)
    train(p.parse_args())
