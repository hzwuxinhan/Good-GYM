"""Verify the reviewer decision and its independent held-out evidence before enabling speech."""
import hashlib
import json
import math
from pathlib import Path

from detector import DETECTOR_SHA256, PREPROCESSING, SELECTION


def require(condition, message):
    if not condition:
        raise ValueError(f"Cue approval: {message}")


def positive_ids(report, field):
    value = report.get(field)
    require(isinstance(value, list) and value and all(isinstance(p, str) and p.strip() for p in value),
            f"{field} needs nonempty anonymous participant IDs")
    require(len(set(value)) == len(value), f"duplicate {field} IDs")
    return set(value)


def count(report, field):
    value = report.get(field)
    require(type(value) is int and value >= 0, f"invalid count {field}")
    return value


def rate(report, field):
    value = report.get(field)
    require(type(value) in (int, float) and math.isfinite(value) and 0 <= value <= 1, f"invalid rate {field}")
    return value


def read_reference(directory, reference, role, model_id, scope):
    require(isinstance(reference, dict), f"missing reference for {role}")
    path = reference.get("path")
    require(isinstance(path, str) and path, f"missing file path for {role}")
    raw = (directory / path).read_bytes()
    require(hashlib.sha256(raw).hexdigest() == reference.get("sha256"), f"{role} SHA-256 mismatch")
    report = json.loads(raw)
    require(isinstance(report, dict) and report.get("schema_version") == 1 and report.get("role") == role,
            f"wrong {role} format")
    require(report.get("partition") == "test" and report.get("model_id") == model_id and report.get("scope") == scope,
            f"{role} is not the held-out report for this exact head and scope")
    return report


def check_accuracy(report):
    people = positive_ids(report, "people")
    development = positive_ids(report, "development_people")
    require(len(people) >= 2 and people.isdisjoint(development), "test participants must be independent of development")
    metrics = report.get("metrics")
    require(isinstance(metrics, dict), "missing accuracy metrics")
    tp, fp, fn = (count(metrics, f"event_{k}") for k in ("tp", "fp", "fn"))
    eligible = count(metrics, "observable_repetitions")
    assessed = count(metrics, "assessed_observable_repetitions")
    negatives = count(metrics, "reviewed_normal_repetitions")
    hidden = count(metrics, "unobservable_repetitions")
    false_hidden = count(metrics, "false_cue_repetitions_unobservable")
    require(tp > 0 and 0 < negatives <= eligible and 0 < assessed <= eligible and 0 <= false_hidden <= hidden and hidden > 0,
            "include observed positives, normals and unobservable cases with valid denominators")
    ci = rate(metrics, "participant_clustered_precision_lcb95")
    require(0.90 <= ci <= tp / (tp + fp), "participant-clustered precision lower bound below target or inconsistent")
    require(tp / (tp + fn) >= 0.75 and assessed / eligible >= 0.80 and false_hidden / hidden <= 0.02,
            "recall, observable coverage or unobservable false cues outside acceptance")
    return development


def check_timing(report, development, limits):
    require(report.get("observed_at") == "audio_start", "real audio start observations required")
    require(count(report, "unreviewed_observations") == 0, "adjudicate every observed audio cue before release approval")
    people = positive_ids(report, "people")
    require(len(people) >= 2 and people.isdisjoint(development), "timing subjects overlap development or lack independent coverage")
    require(isinstance(limits, dict), "timing_limits missing")
    minimum = rate(limits, "min_window_hit_rate")
    maximum = rate(limits, "max_extra_fraction")
    require(minimum > 0 and maximum < 1, "timing acceptance limits cannot allow all misses or all extra cues")
    cases = report.get("cases")
    require(isinstance(cases, dict), "missing timing cases")
    total_ref = total_obs = 0
    for key in ("correction", "confirmation"):
        result = cases.get(key)
        require(isinstance(result, dict), f"missing {key} timing evaluation")
        refs, hits, missed, duplicate, outside = (count(result, name) for name in
                                                  ("references", "hits", "missed", "duplicate", "outside_window"))
        require(hits + missed == refs, f"inconsistent {key} timing evidence")
        extra = duplicate + outside
        if key == "correction":
            require(refs > 0 and hits > 0, "observed correction hit and reference windows are required")
            require(hits / refs >= minimum and extra / (hits + extra) <= maximum,
                    "correction timing misses or extra cues exceed reviewed limits")
        else:
            require(hits + extra == 0, "learned confirmation speech is outside this release scope")
        total_ref += refs
        total_obs += hits + extra
    require(count(report, "reference_count") == total_ref and count(report, "observed_count") == total_obs,
            "timing totals disagree with correction and confirmation records")


def approve(path, manifest):
    path = Path(path)
    raw = path.read_bytes()
    approval = json.loads(raw)
    require(isinstance(approval, dict) and approval.get("schema_version") == 1 and approval.get("decision") == "approve",
            "reviewer must explicitly approve schema version 1")
    for key in ("reviewer", "representative_population"):
        require(isinstance(approval.get(key), str) and approval[key].strip(), f"missing {key}")
    require(approval.get("cue_types") == ["correction"], "current app release supports learned correction speech only")
    require(
        manifest.get("detector_sha256") == DETECTOR_SHA256
        and manifest.get("detector_preprocessing") == PREPROCESSING
        and manifest.get("detector_selection") == SELECTION,
        "use the app's validated YOLOX-nano weights, preprocessing and person selection contract",
    )
    scope = {k: manifest[k] for k in ("exercise", "view", "criterion")}
    model_id = manifest["model_id"]
    require(approval.get("model_id") == model_id and approval.get("scope") == scope, "approval model or scope mismatch")
    fitness = read_reference(path.parent, approval.get("accuracy_report"), "form_accuracy_evaluation", model_id, scope)
    timing = read_reference(path.parent, approval.get("timing_report"), "cue_timing_evaluation", model_id, scope)
    development = check_accuracy(fitness)
    check_timing(timing, development, approval.get("timing_limits"))
    return hashlib.sha256(raw).hexdigest()
