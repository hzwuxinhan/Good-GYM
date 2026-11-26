import csv
import json
import tempfile
import unittest
from pathlib import Path

import numpy as np
from evaluate_cues import Window, evaluate, match, reference
from features import file_hash
from prepare_qevd import FIELDS, prepare, review_rows


class CueTest(unittest.TestCase):
    def test_qevd_dense_spans_clocks_and_trailing_feedback(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            base = 1_700_000_000.0
            frames = np.array([0, 30, 75, 120, 160, 210, 245]) * 1_000_000 + int(
                base * 1e9
            )
            np.save(root / "t.npy", frames)
            record = {
                "long_range_video_file": "a.mp4",
                "video_timestamps": "t.npy",
                "feedbacks": [
                    "",
                    "test text",
                    "test text",
                    "",
                    "",
                    "transition",
                    "transition",
                ],
                "feedback_timestamps": [base + 28800 + 0.04, base + 28800 + 0.225],
                "is_transition": [0, 1],
            }
            rows = list(review_rows(record, root))
            self.assertEqual(
                [(r["frame_first"], r["frame_last"]) for r in rows],
                [(0, 0), (1, 2), (3, 4), (5, 6)],
            )
            self.assertTrue(
                all(
                    r["kind"] == "unreviewed" and r["visible_onset_s"] == ""
                    for r in rows
                )
            )
            self.assertEqual(rows[0]["source_feedback_s"], "")
            self.assertAlmostEqual(rows[1]["source_feedback_s"], 0.04, places=5)
            self.assertEqual(rows[3]["source_transition"], 1)
            (root / "feedbacks_long_range.json").write_text(json.dumps([record]))
            prepare(root, root / "review.csv")
            with self.assertRaises(FileExistsError):
                prepare(root, root / "review.csv")
            record["feedback_timestamps"] = [base + 0.04, base + 0.225]
            with self.assertRaisesRegex(ValueError, "clock"):
                list(review_rows(record, root))

    def test_one_to_one_matching_with_overlaps_and_duplicate(self):
        ws = [Window("later_end", 0.1, 0.8, 0.05), Window("early_end", 0.2, 0.5, 0.12)]
        hits, extras = match(ws, [0.32, 0.4, 0.46, 0.8])
        self.assertEqual(
            [(w.id, t) for w, t in hits], [("early_end", 0.32), ("later_end", 0.4)]
        )
        self.assertEqual(extras, [(0.46, "duplicate"), (0.8, "outside_window")])

    def test_full_evaluation_is_scoped_and_separates_audio_from_visual_decisions(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            head = root / "head.json"
            scope = {
                "exercise": "squat",
                "view": "front",
                "criterion": "test-criterion",
            }
            head.write_text(json.dumps(scope))
            base = dict.fromkeys(FIELDS, "")
            base.update(scope)
            base.update(
                video_file="take.mp4",
                person_id="p1",
                partition="test",
                reviewer="coach1",
            )
            rows = [
                dict(
                    base,
                    event_id="E1",
                    kind="correction",
                    review_start_s=0,
                    review_end_s=1,
                    window_start_s=0.3,
                    window_end_s=0.5,
                    visible_onset_s=0.1,
                ),
                dict(
                    base,
                    event_id="E2",
                    kind="confirmation",
                    review_start_s=1,
                    review_end_s=1.8,
                    window_start_s=1.2,
                    window_end_s=1.6,
                    visible_onset_s=1.15,
                ),
            ]
            with (root / "r.csv").open("w", newline="") as dst:
                w = csv.DictWriter(dst, FIELDS)
                w.writeheader()
                w.writerows(rows)
            pred = []
            for i, (t, kind) in enumerate(
                [
                    (0.43, "correction"),
                    (0.45, "correction"),
                    (0.92, "correction"),
                    (2, "confirmation"),
                ]
            ):
                pred.append(
                    dict(
                        scope,
                        video_file="take.mp4",
                        cue_s=t,
                        cue_id=str(i),
                        kind=kind,
                        model_id=file_hash(head),
                        observed_at="audio_start",
                    )
                )
            with (root / "p.csv").open("w", newline="") as dst:
                w = csv.DictWriter(dst, list(pred[0]))
                w.writeheader()
                w.writerows(pred)
            report = evaluate(
                root / "r.csv", root / "p.csv", head, "test", "audio_start"
            )
            c = report["cases"]["correction"]
            self.assertEqual(
                (
                    c["hits"],
                    c["duplicate"],
                    c["outside_window"],
                    report["reference_count"],
                    report["observed_count"],
                    report["unreviewed_observations"],
                ),
                (1, 1, 1, 2, 3, 1),
            )
            self.assertAlmostEqual(c["p95_delay_from_visible_s"], 0.33)
            self.assertEqual(report["cases"]["confirmation"]["missed"], 1)
            with self.assertRaisesRegex(ValueError, "separately"):
                evaluate(root / "r.csv", root / "p.csv", head, "test", "decision")
            rows[1]["partition"] = "train"
            with self.assertRaisesRegex(ValueError, "Conflicting"):
                reference(rows, scope, "test")


if __name__ == "__main__":
    unittest.main()
