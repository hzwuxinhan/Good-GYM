"""Person selection for the repository's YOLOX-nano graph with embedded class-wise NMS."""

import numpy as np

PREPROCESSING = "yolox_bgr416_top_left_v1"
SELECTION = "coco_person_score030_nms065_top100_v2"
DETECTOR_SHA256 = "1450966de24902b18aada1a78913d7efd8fc8dcd51bd4d0d5591476bd4a38821"


def letterbox(bgr):
    import cv2

    height, width = bgr.shape[:2]
    ratio = min(416 / width, 416 / height)
    resized_width, resized_height = int(width * ratio), int(height * ratio)
    if min(resized_width, resized_height) == 0:
        raise ValueError("Frame aspect ratio cannot be represented on the YOLOX input")
    canvas = np.full((416, 416, 3), 114, dtype=np.uint8)
    canvas[:resized_height, :resized_width] = cv2.resize(
        bgr, (resized_width, resized_height), interpolation=cv2.INTER_LINEAR
    )
    return np.ascontiguousarray(canvas.transpose(2, 0, 1)[None], dtype=np.float32), ratio


def detect_people(session, bgr):
    image, ratio = letterbox(bgr)
    detections, labels = session.run(["dets", "labels"], {"input": image})
    detections = detections[0]
    selected = (labels[0] == 0) & (detections[:, 4] > 0.3)
    return detections[selected, :4] / ratio


def select_candidates(boxes, scores):
    """Reference for the phone: class-wise NMS, global top 100, then COCO person."""
    survivors = []
    active_rows, active_classes = np.nonzero(scores > 0.3)
    areas = np.maximum(0, boxes[:, 2] - boxes[:, 0]) * np.maximum(0, boxes[:, 3] - boxes[:, 1])
    for cls in np.unique(active_classes):
        idx = active_rows[active_classes == cls]
        order = idx[np.argsort(-scores[idx, cls], kind="stable")]
        kept = 0
        while len(order) and kept < 200:
            index = order[0]
            survivors.append((scores[index, cls], int(cls), index))
            kept += 1
            others = order[1:]
            extent = np.maximum(0, np.minimum(boxes[others, 2:], boxes[index, 2:]) -
                                np.maximum(boxes[others, :2], boxes[index, :2]))
            overlap = extent[:, 0] * extent[:, 1]
            union = areas[index] + areas[others] - overlap
            iou = np.divide(overlap, union, out=np.zeros_like(overlap), where=union > 0)
            order = others[iou <= 0.65]
    survivors.sort(key=lambda row: -row[0])
    indices = [index for _, cls, index in survivors[:100] if cls == 0]
    return boxes[indices]
