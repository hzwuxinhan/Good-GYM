"""Regression checks for explicit, scoped, content-bound release approvals."""
from copy import deepcopy
import hashlib
import json
from pathlib import Path
import tempfile
import unittest

from release import approve
from detector import DETECTOR_SHA256, PREPROCESSING, SELECTION


def write(path, value):
    raw = json.dumps(value, allow_nan=False).encode()
    path.write_bytes(raw)
    return {"path": path.name, "sha256": hashlib.sha256(raw).hexdigest()}


class CueApprovalTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        scope = {"exercise": "test_movement", "view": "test_view", "criterion": "test_error"}
        self.manifest = {**scope, "model_id": "test-head-id", "detector_sha256": DETECTOR_SHA256,
                         "detector_preprocessing": PREPROCESSING, "detector_selection": SELECTION}
        common = {"schema_version": 1, "scope": scope, "model_id": "test-head-id",
                  "partition": "test", "people": ["blind-a", "blind-b"]}
        self.quality = {**common, "role": "form_accuracy_evaluation", "development_people": ["train-a"],
                        "metrics": {"event_tp": 100, "event_fp": 2, "event_fn": 5,
                                    "participant_clustered_precision_lcb95": 0.92,
                                    "observable_repetitions": 350, "assessed_observable_repetitions": 340,
                                    "reviewed_normal_repetitions": 100, "unobservable_repetitions": 50,
                                    "false_cue_repetitions_unobservable": 0}}
        empty = {"references": 0, "hits": 0, "missed": 0, "duplicate": 0, "outside_window": 0}
        self.timing = {**common, "role": "cue_timing_evaluation", "observed_at": "audio_start", "unreviewed_observations": 0,
                       "reference_count": 10, "observed_count": 10,
                       "cases": {"correction": dict(empty, references=10, hits=9, missed=1, duplicate=1),
                                 "confirmation": empty}}
        self.approval = {"schema_version": 1, "decision": "approve", "reviewer": "unit test",
                         "representative_population": "test-only fabricated inputs",
                         "model_id": "test-head-id", "scope": scope, "cue_types": ["correction"],
                         "timing_limits": {"min_window_hit_rate": 0.9, "max_extra_fraction": 0.1}}

    def files(self, quality=None, timing=None, **overrides):
        result = dict(self.approval, **overrides)
        result["accuracy_report"] = write(self.root / "accuracy.json", quality or self.quality)
        result["timing_report"] = write(self.root / "timing.json", timing or self.timing)
        path = self.root / "approval.json"
        write(path, result)
        return path

    def test_explicit_review_returns_only_digest(self):
        path = self.files()
        self.assertEqual(approve(path, self.manifest), hashlib.sha256(path.read_bytes()).hexdigest())

    def test_tampered_report_or_model_identity_cannot_approve(self):
        path = self.files()
        (self.root / "accuracy.json").write_bytes(b"{}")
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            approve(path, self.manifest)
        mismatched = dict(self.manifest, model_id="another-head")
        with self.assertRaisesRegex(ValueError, "model or scope"):
            approve(self.files(), mismatched)

    def test_low_accuracy_or_missing_negative_controls_rejected(self):
        for field, value in (("event_fp", 30), ("event_fn", 70), ("unobservable_repetitions", 0),
                             ("false_cue_repetitions_unobservable", 20), ("reviewed_normal_repetitions", 0)):
            with self.subTest(field=field):
                report = deepcopy(self.quality)
                report["metrics"][field] = value
                with self.assertRaises(ValueError):
                    approve(self.files(quality=report), self.manifest)

    def test_older_detector_heads_cannot_enable_speech(self):
        for key in ("detector_sha256", "detector_preprocessing", "detector_selection"):
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, "YOLOX"):
                approve(self.files(), dict(self.manifest, **{key: "old"}))

    def test_overlap_decision_timestamps_and_unsupported_scope_rejected(self):
        changes = [{"people": ["train-a", "blind-b"]}, {"observed_at": "decision"}, {"partition": "validation"},
                   {"unreviewed_observations": 1},
                   {"observed_count": 5}, {"scope": dict(self.manifest, view="other")}]
        for patch in changes:
            with self.subTest(patch=patch), self.assertRaises(ValueError):
                approve(self.files(timing=dict(self.timing, **patch)), self.manifest)
        with self.assertRaises(ValueError):
            approve(self.files(cue_types=["correction", "confirmation"]), self.manifest)


if __name__ == "__main__":
    unittest.main()
