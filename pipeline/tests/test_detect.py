"""deidentify/detect.py의 박스 바꾸기·한 줄 만들기 테스트 (D-346). 영상·모델 없이 돈다."""

from pipeline.deidentify.detect import make_line, to_dets

# 보임_1변 입력의 분석 크롭 (원본 픽셀)
CROP = (470, 232, 1765, 960)


def _raw(category_id, score, box):
    return {"category_id": category_id, "score": score, "box": box}


def test_box_becomes_original_pixels_rounded_outward():
    dets = to_dets([_raw(0, 0.5, [10.4, 20.6, 50.2, 60.1])], CROP)
    assert dets == [{"cls": "face", "bbox": [480, 252, 521, 293], "conf": 0.5}]


def test_threshold_differs_by_class():
    box = [10, 10, 30, 30]
    raw = [_raw(0, 0.19, box), _raw(0, 0.20, box), _raw(1, 0.19, box), _raw(1, 0.20, box)]
    dets = to_dets(raw, CROP)
    # 같은 자리여도 클래스가 다르면 합치지 않는다
    assert [(det["cls"], det["conf"]) for det in dets] == [("face", 0.2), ("plate", 0.2)]


def test_box_is_cut_at_crop_edge_and_dropped_when_outside():
    raw = [_raw(0, 0.5, [-5, -3, 2000, 900]), _raw(0, 0.5, [1300, 10, 1320, 30])]
    dets = to_dets(raw, CROP)
    assert [det["bbox"] for det in dets] == [[470, 232, 1765, 960]]


def test_line_without_boxes_has_empty_list():
    assert make_line(104.40834, []) == '{"t": 104.4083, "dets": []}'


def test_overlapping_boxes_of_same_class_become_one():
    # 첫째·둘째가 겹치고, 셋째는 둘째와만 겹친다 (이어서 하나가 된다). 넷째는 떨어져 있다
    raw = [
        _raw(0, 0.3, [10, 10, 30, 30]),
        _raw(0, 0.5, [25, 20, 45, 40]),
        _raw(0, 0.2, [40, 35, 60, 50]),
        _raw(0, 0.4, [200, 200, 220, 220]),
    ]
    dets = to_dets(raw, CROP)
    assert sorted((det["bbox"], det["conf"]) for det in dets) == [
        ([480, 242, 530, 282], 0.5),
        ([670, 432, 690, 452], 0.4),
    ]


def test_low_score_boxes_are_kept_down_to_floor_but_not_merged():
    # 얼굴 하한 0.04, 번호판 하한 0.08. 하한 미만은 버린다
    raw = [
        _raw(0, 0.5, [10, 10, 30, 30]),
        _raw(0, 0.1, [25, 20, 45, 40]),  # 위 박스와 겹치지만 임계값보다 낮아 합치지 않는다
        _raw(0, 0.03, [100, 100, 120, 120]),
        _raw(1, 0.08, [200, 200, 220, 220]),
        _raw(1, 0.07, [300, 300, 320, 320]),
    ]
    dets = to_dets(raw, CROP, keep_low=True)
    assert [(det["cls"], det["bbox"], det["conf"]) for det in dets] == [
        ("face", [480, 242, 500, 262], 0.5),
        ("face", [495, 252, 515, 272], 0.1),
        ("plate", [670, 432, 690, 452], 0.08),
    ]


def test_large_box_needs_higher_score():
    # 높이 60픽셀 이상인 박스는 0.3 이상이어야 바로 가린다. 작은 박스는 0.2부터다
    raw = [
        _raw(0, 0.26, [10, 10, 390, 229]),  # 크고 점수가 낮다
        _raw(0, 0.30, [400, 10, 500, 70]),  # 크고 0.3이다
        _raw(0, 0.26, [600, 10, 640, 69]),  # 높이 59
    ]
    assert [det["conf"] for det in to_dets(raw, CROP)] == [0.3, 0.26]
    # 남길 때는 바로 가리는 박스 뒤에 붙는다
    assert [det["conf"] for det in to_dets(raw, CROP, keep_low=True)] == [0.3, 0.26, 0.26]


def test_boxes_are_not_merged_when_merged_box_would_stop_being_masked():
    # 높이 40인 두 박스(0.25)를 합치면 높이 70이 되어 큰 박스 점수 0.3에 못 미친다. 합치지 않고 둘 다 가린다
    raw = [_raw(0, 0.25, [10, 10, 40, 50]), _raw(0, 0.25, [15, 40, 45, 80])]
    dets = to_dets(raw, CROP)
    assert [det["bbox"][3] - det["bbox"][1] for det in dets] == [40, 40]

    # 점수가 0.3 이상이면 전처럼 합친다
    raw = [_raw(0, 0.35, [10, 10, 40, 50]), _raw(0, 0.25, [15, 40, 45, 80])]
    dets = to_dets(raw, CROP)
    assert [(det["bbox"][3] - det["bbox"][1], det["conf"]) for det in dets] == [(70, 0.35)]
