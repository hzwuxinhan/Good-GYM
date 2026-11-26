"""Regression tests for matching the person selection used during extraction and on iOS."""
import unittest
from unittest.mock import Mock
import numpy as np
from detector import detect_people, letterbox, select_candidates


class DetectorTests(unittest.TestCase):
    def test_letterbox_is_upper_left_bgr_byte_values_and_floor_size(self):
        frame = np.full((7, 13, 3), [7, 31, 130], dtype=np.uint8)
        tensor, ratio = letterbox(frame)
        self.assertEqual(tensor.shape, (1, 3, 416, 416))
        self.assertEqual(tensor.dtype, np.float32)
        self.assertEqual(ratio, 32.0)
        np.testing.assert_array_equal(tensor[0, :, 223, 410], [7, 31, 130])
        np.testing.assert_array_equal(tensor[0, :, 224, 410], [114, 114, 114])

    def test_graph_labels_filter_nonpeople_and_strict_threshold(self):
        session = Mock()
        session.run.return_value = (
            np.array([[[20, 40, 80, 120, .72], [4, 4, 8, 8, .8], [16, 8, 12, 8, .30]]], np.float32),
            np.array([[0, 32, 0]], np.int64),
        )
        actual = detect_people(session, np.zeros((104, 208, 3), np.uint8))
        np.testing.assert_array_equal(actual, [[10, 20, 40, 60]])

    def test_nms_per_class_then_global_cap(self):
        boxes = np.array([[0, 0, 4, 4], [0, 0, 4, 4], [6, 0, 10, 4]], np.float32)
        scores = np.array([[.81, .98], [.75, .95], [.7, 0]], np.float32)
        np.testing.assert_array_equal(select_candidates(boxes, scores), boxes[[0, 2]])
        # One hundred higher-scoring non-person objects exclude the person from the graph's top 100.
        x = np.arange(101, dtype=np.float32) * 5
        boxes = np.stack((x, x, x + 2, x + 2), axis=1)
        scores = np.zeros((101, 2), np.float32)
        scores[0, 0] = .70
        scores[1:, 1] = .80
        self.assertEqual(select_candidates(boxes, scores).shape, (0, 4))


if __name__ == "__main__":
    unittest.main()
