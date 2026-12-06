"""정지 장면(9단계)의 타일 자리·중복 합치기·조각 잇기·탐지 목록 만들기. 영상·모델 없이 본다."""

from types import SimpleNamespace

import numpy as np
import pytest

from pipeline import still
from pipeline.still import (
    build_detections,
    hull_polygon,
    is_cut_box,
    merge_duplicates,
    sort_left_to_right,
    tile_starts,
    to_frame,
)


def _vehicle(conf, rows, cols, bbox, cls="car"):
    """rows·cols는 (시작, 끝+1)이다. 그 칸만 참인 10×10 마스크를 가진 탐지 하나."""
    mask = np.zeros((10, 10), dtype=bool)
    mask[rows[0] : rows[1], cols[0] : cols[1]] = True
    return {"mask": mask, "bbox": bbox, "conf": conf, "cls": cls}


def _abc():
    a = _vehicle(0.9, (0, 10), (0, 6), [0.0, 0.0, 6.0, 10.0])  # 열 0~5 전체 (60칸)
    b = _vehicle(0.5, (0, 10), (2, 8), [2.0, 0.0, 8.0, 10.0])  # 열 2~7 전체. A와 IoU 0.5
    c = _vehicle(0.7, (0, 2), (8, 10), [6.0, 0.0, 10.0, 2.0], "truck")  # 박스만 A·B와 겹친다
    return a, b, c


def test_overlapping_masks_become_one_vehicle():
    a, b, _ = _abc()
    groups = merge_duplicates([b, a])
    assert len(groups) == 1
    assert groups[0]["conf"] == 0.9
    assert groups[0]["bbox"] == [0.0, 0.0, 8.0, 10.0]


def test_box_overlap_alone_does_not_merge():
    assert len(merge_duplicates(list(_abc()))) == 2


def test_two_mask_pieces_become_one_hull():
    mask = np.zeros((10, 10), dtype=bool)
    mask[2:6, 0:3] = True
    mask[2:6, 6:9] = True
    assert sorted(hull_polygon(mask)) == [[0, 2], [0, 5], [8, 2], [8, 5]]


def test_det_id_goes_left_to_right_with_four_keys():
    a, b, c = _abc()
    detections = build_detections(sort_left_to_right(merge_duplicates([c, b, a])))
    assert [(d["det_id"], d["bbox"][0]) for d in detections] == [(1, 0), (2, 6)]
    assert all(set(d) == {"det_id", "bbox", "conf", "polygon"} for d in detections)


def test_no_detection_gives_empty_list():
    assert build_detections(sort_left_to_right(merge_duplicates([]))) == []


@pytest.mark.parametrize(
    ("length", "tile_size", "starts"),
    [
        (1920, 640, [0, 427, 853, 1280]),
        (1080, 640, [0, 440]),
        (1920, 1080, [0, 840]),
        (1080, 1080, [0]),
        (3840, 1408, [0, 811, 1621, 2432]),
        (500, 640, [0]),
    ],
)
def test_tile_starts(length, tile_size, starts):
    assert tile_starts(length, tile_size) == starts


def test_box_touching_inner_tile_edge_is_cut():
    tile = (427, 0, 1067, 640)  # 위는 프레임 가장자리, 왼쪽·오른쪽·아래는 안쪽 경계
    assert is_cut_box([300.0, 100.0, 638.0, 300.0], tile, 1920, 1080)  # 오른쪽 변이 경계에 닿음
    assert is_cut_box([0.0, 0.0, 200.0, 200.0], tile, 1920, 1080)  # 왼쪽이 안쪽 경계
    assert not is_cut_box([50.0, 50.0, 500.0, 500.0], tile, 1920, 1080)


def test_box_touching_frame_edge_is_not_cut():
    assert not is_cut_box([0.0, 0.0, 200.0, 200.0], (0, 0, 640, 640), 1920, 1080)


def test_tile_detection_moves_to_frame_coordinates():
    tile_mask = np.zeros((640, 640), dtype=bool)
    tile_mask[30:33, 20:23] = True
    vehicle = {"mask": tile_mask, "bbox": [10.0, 20.0, 110.0, 220.0], "conf": 0.6, "cls": "car"}
    moved = to_frame(vehicle, (427, 440, 1067, 1080), 1920, 1080)
    assert moved["bbox"] == [437.0, 460.0, 537.0, 660.0]
    assert moved["mask"].shape == (1080, 1920)
    assert moved["mask"].sum() == 9
    assert moved["mask"][470:473, 447:450].all()


def test_small_mask_inside_big_mask_becomes_one_vehicle():
    big = _vehicle(0.9, (0, 10), (0, 10), [0.0, 0.0, 10.0, 10.0])  # 100칸
    small = _vehicle(0.5, (0, 1), (0, 10), [0.0, 0.0, 10.0, 1.0])  # 그 안의 10칸. IoU 0.1
    assert len(merge_duplicates([small, big])) == 1


def test_slightly_overlapping_masks_stay_two_vehicles():
    a = _vehicle(0.9, (0, 5), (0, 10), [0.0, 0.0, 10.0, 5.0])  # 50칸
    b = _vehicle(
        0.5, (4, 10), (0, 10), [0.0, 4.0, 10.0, 10.0]
    )  # 60칸. 겹침 10칸: IoU 0.1, 비율 0.2
    assert len(merge_duplicates([a, b])) == 2


def test_open_model_uses_given_model_without_opening(monkeypatch):
    # 워커가 연 모델을 받으면 가중치 파일을 열지 않는다 (D-445)
    monkeypatch.setattr(still, "open_yolo", lambda path: pytest.fail("모델을 다시 열면 안 된다"))
    given = SimpleNamespace(names={0: still.STILL_CLASS_NAMES[0], 1: "다른 것"})
    model, class_ids, _ = still._open_model("none.pt", given)
    assert model is given and class_ids == [0]
