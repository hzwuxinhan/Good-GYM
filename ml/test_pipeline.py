import csv
import tempfile
import unittest
from pathlib import Path

import numpy as np
from features import FEATURES, cache_path, frame_features, windows
from prepare_rehab26 import import_squats
from train import Bag, evaluate_timing, optimise


class PipelineTest(unittest.TestCase):
    def test_window_is_causal_and_resets(self):
        t = np.array([0, 0.07, 0.14, 0.5, 0.57, 0.64])
        f = np.repeat(np.arange(1, 7, dtype=np.float32)[:, None], FEATURES, axis=1)
        seen = [True, True, True, True, False, True]
        x = windows(t, f, seen)
        np.testing.assert_array_equal(x[:2], windows(t[:2], f[:2], seen[:2]))
        self.assertEqual(np.count_nonzero(x[3]), FEATURES)
        self.assertFalse(x[4].any())
        self.assertEqual(np.count_nonzero(x[5]), FEATURES)

    def test_coco_gate_and_coordinate_units(self):
        p = np.zeros((17, 3), np.float32)
        p[:, 2] = 0.55
        p[5:7, 1] = 0.3
        p[11:13, 1] = 0.5
        p[13, :2] = [0.25, 0.6]
        feat, obs = frame_features(p, [11, 12, 13])
        self.assertTrue(obs)
        np.testing.assert_allclose(
            feat.reshape(17, 3)[13], [48 / 51.2, 0.5, 1], rtol=1e-5
        )
        p[13, 2] = 0.29
        feat, obs = frame_features(p, [11, 12, 13])
        self.assertFalse(obs)
        np.testing.assert_equal(feat.reshape(17, 3)[13], 0)
        p[5, 2] = 0
        self.assertFalse(frame_features(p, [11])[0].any())

    def test_rehab_selects_real_dictionary_codes_and_relative_camera_view(self):
        with tempfile.TemporaryDirectory() as tmp:
            r = Path(tmp)
            vid = r / "videos"
            vid.mkdir()
            for n in (1, 2, 3):
                (vid / f"ex6_p1_cam{n}.mp4").touch()
            (r / "Error_types.csv").write_text(
                "exercise_id;error_code;error_description\n6;07;Knees angle inward\n6;08;Raised heels\n"
            )
            (r / "Segmentation.csv").write_text(
                "exercise_id;video_id;person;person_orientation;repetition_number;first_frame;last_frame;correctness_score;error_description;additional_errors\n"
                "6;ex6_p1;p1;45;1;0;29;5;08;07\n"
                "6;ex6_p1;p1;90;1;60;89;1;;\n"
                "6;ex6_p1;p1;0;2;90;119;5;08;\n"
            )
            out = r / "out.csv"
            import_squats(r, vid, out, 10)
            with out.open() as src:
                rows = list(csv.DictReader(src))
            self.assertEqual([r["judgement"] for r in rows], ["present", "absent"])
            self.assertEqual(
                [r["video_file"] for r in rows], ["ex6_p1_cam2.mp4", "ex6_p1_cam3.mp4"]
            )
            self.assertEqual(float(rows[0]["rep_end_s"]), 1.0)
            self.assertEqual(rows[0]["first_visible_s"], "")

    def test_timing_uses_only_annotated_intervals(self):
        import unittest.mock

        times = np.array([0.0, 0.07, 0.14, 0.21])
        x = np.ones((len(times), 32 * FEATURES), dtype=np.float32)
        marked = Bag(
            "A", "v", "present", x, np.array([False, True, True, False]), times, 0.06
        )
        weak = Bag("A", "v", "present", x, None, times, None)
        with unittest.mock.patch(
            "train.predict", return_value=np.array([0.7, 0.2, 0.9, 0.2])
        ):
            result = evaluate_timing([marked, weak], None, 0.5)
        self.assertEqual(result["annotated_intervals"], 1)
        self.assertEqual(result["repetitions_flagged_before_onset"], 1)
        self.assertEqual(result["detected_inside"], 1)
        self.assertAlmostEqual(result["median_detection_delay_s"], 0.08)

    def test_unknown_examples_never_train_as_negatives(self):
        x = np.ones((1, 32 * FEATURES), dtype=np.float32)
        positive = Bag("A", "v", "present", x, None, np.array([0.0]), None)
        missing = Bag("A", "v", "unobservable", x, None, np.array([0.0]), None)
        with self.assertRaisesRegex(ValueError, "positive and negative"):
            optimise([positive, missing], 3, 1)

    def test_cache_cannot_escape_directory(self):
        for name in ("/x", "../x", "sub/../../x"):
            with self.assertRaises(ValueError):
                cache_path(".", name)


if __name__ == "__main__":
    unittest.main()
