"""deidentify/detect.py의 박스 바꾸기·한 줄 만들기·묶어 넣기 테스트 (D-346, D-443). 영상·모델 없이 돈다."""

import threading
from types import SimpleNamespace

import numpy as np
import pytest

from pipeline.deidentify.detect import (
    BatchStats,
    DetectError,
    detect_prepared,
    iter_detect_flags,
    iter_detected,
    make_line,
    prepare_frame,
    to_dets,
)

# 처리 시간 기록기를 연 채로 돌린다 (D-449)
pytestmark = pytest.mark.usefixtures("timing_lines")

# 보임_1변 입력의 분석 크롭 (원본 픽셀)
CROP = (470, 232, 1765, 960)


def _raw(category_id, score, box):
    return {"category_id": category_id, "score": score, "box": box}


def test_box_becomes_original_pixels_rounded_outward():
    dets = to_dets([_raw(0, 0.5, [10.4, 20.6, 50.2, 60.1])], CROP)
    assert dets == [{"cls": "face", "bbox": [480, 252, 521, 293], "conf": 0.5}]


def test_threshold_differs_by_class():
    box = [10, 10, 30, 30]
    # 얼굴은 0.3, 번호판은 0.2부터 가린다 (D-420)
    raw = [_raw(0, 0.29, box), _raw(0, 0.30, box), _raw(1, 0.19, box), _raw(1, 0.20, box)]
    dets = to_dets(raw, CROP)
    # 같은 자리여도 클래스가 다르면 합치지 않는다
    assert [(det["cls"], det["conf"]) for det in dets] == [("face", 0.3), ("plate", 0.2)]


def test_box_is_cut_at_crop_edge_and_dropped_when_outside():
    raw = [_raw(0, 0.5, [-5, -3, 2000, 900]), _raw(0, 0.5, [1300, 10, 1320, 30])]
    dets = to_dets(raw, CROP)
    assert [det["bbox"] for det in dets] == [[470, 232, 1765, 960]]


def test_line_without_boxes_has_empty_list():
    assert make_line(104.40834, []) == '{"t": 104.4083, "dets": []}'


def test_line_of_frame_not_detected_has_null():
    # 탐지하지 않은 프레임은 빈 목록이 아니라 null이다 (D-440)
    assert make_line(104.44181, None) == '{"t": 104.4418, "dets": null}'


def test_detect_frames_are_picked_at_10fps_across_a_clip_gap():
    # 30fps 프레임. 5.0667초 뒤에 다음 클립(12.07초)으로 건너뛴다
    times = [5.0000, 5.0333, 5.0667, 12.0700, 12.1033, 12.1367, 12.1700, 12.2033]

    flags = list(iter_detect_flags(times))

    # 건너뛴 뒤의 첫 프레임(12.07)은 탐지하고, 그다음 목표는 12.1초·12.2초다
    assert flags == [True, False, False, True, True, False, False, True]


def test_overlapping_boxes_of_same_class_become_one():
    # 첫째·둘째가 겹치고, 셋째는 둘째와만 겹친다 (이어서 하나가 된다). 넷째는 떨어져 있다
    raw = [
        _raw(0, 0.3, [10, 10, 30, 30]),
        _raw(0, 0.5, [25, 20, 45, 40]),
        _raw(0, 0.35, [40, 35, 60, 50]),
        _raw(0, 0.4, [200, 200, 220, 220]),
    ]
    dets = to_dets(raw, CROP)
    assert sorted((det["bbox"], det["conf"]) for det in dets) == [
        ([480, 242, 530, 282], 0.5),
        ([670, 432, 690, 452], 0.4),
    ]


def test_large_box_needs_higher_score():
    # 높이 60픽셀 이상인 박스는 얼굴 0.4, 번호판 0.3 이상이어야 가린다 (D-420)
    raw = [
        _raw(0, 0.36, [10, 10, 390, 229]),  # 큰 얼굴, 점수가 낮다
        _raw(0, 0.40, [400, 10, 500, 70]),  # 큰 얼굴, 0.4다
        _raw(0, 0.36, [600, 10, 640, 69]),  # 얼굴 높이 59
        _raw(1, 0.26, [10, 300, 390, 519]),  # 큰 번호판, 점수가 낮다
        _raw(1, 0.30, [400, 300, 500, 360]),  # 큰 번호판, 0.3이다
        _raw(1, 0.26, [600, 300, 640, 359]),  # 번호판 높이 59
    ]
    assert sorted((det["cls"], det["conf"]) for det in to_dets(raw, CROP)) == [
        ("face", 0.36),
        ("face", 0.4),
        ("plate", 0.26),
        ("plate", 0.3),
    ]


def test_boxes_are_not_merged_when_merged_box_would_stop_being_masked():
    # 높이 40인 두 얼굴 박스(0.35)를 합치면 높이 70이 되어 큰 얼굴 점수 0.4에 못 미친다. 합치지 않고 둘 다 가린다
    raw = [_raw(0, 0.35, [10, 10, 40, 50]), _raw(0, 0.35, [15, 40, 45, 80])]
    dets = to_dets(raw, CROP)
    assert [det["bbox"][3] - det["bbox"][1] for det in dets] == [40, 40]

    # 점수가 0.4 이상이면 전처럼 합친다
    raw = [_raw(0, 0.45, [10, 10, 40, 50]), _raw(0, 0.35, [15, 40, 45, 80])]
    dets = to_dets(raw, CROP)
    assert [(det["bbox"][3] - det["bbox"][1], det["conf"]) for det in dets] == [(70, 0.45)]


# ── 묶어 넣기, 읽는 스레드, 스레드로 줄이기 (D-443) ──

# 작은 가짜 화면(80×60)의 분석 크롭. 폭 40, 높이 30이라 여백을 붙이면 40×40이 된다
SMALL_CROP = (10, 10, 50, 40)
# 스레드가 이 시간 안에 끝나지 않으면 멈춰 선 것으로 본다 (초)
FINISH_WITHIN_SEC = 5


def _screen(tag: int) -> np.ndarray:
    """크롭의 왼쪽 위 픽셀에 표(tag)를 적은 가짜 화면."""
    image = np.zeros((60, 80, 3), np.uint8)
    image[10, 10] = tag
    return image


def _dets_of(tag: int) -> list[dict]:
    """가짜 탐지기가 표 tag인 화면에 내는 박스를 to_dets가 바꾼 모습."""
    return [{"cls": "face", "bbox": [10 + tag, 10, 15 + tag, 15], "conf": 0.9}]


class _FakeDetector:
    """저자 Detector 대신 쓴다. 줄인 텐서 대신 화면의 표를 넘기고, 표마다 다른 박스를 낸다."""

    def __init__(self, capacity: int | None = None, error: Exception | None = None):
        self.capacity = (
            capacity  # 한 번에 받는 장수. 넘으면 메모리 부족 예외를 낸다. None이면 다 받는다
        )
        self.error = error  # 있으면 호출마다 이 예외를 낸다
        self.call_sizes: list[int] = []  # 모델 호출마다 받은 장수
        self.image_sizes: list[tuple[int, int]] = []  # 모델 호출이 받은 크기
        self.preprocessed = 0

    def preprocess(self, image):
        self.preprocessed += 1  # 줄이기 스레드 여럿이 부르지만 테스트 2(스레드 없음)에서만 센다
        return image.getpixel((0, 0))[0]

    def predict_preprocessed(self, prepared, image_sizes, score_threshold):
        self.call_sizes.append(len(prepared))
        self.image_sizes += image_sizes
        if self.error is not None:
            raise self.error
        if self.capacity is not None and len(prepared) > self.capacity:
            raise RuntimeError("MPS backend out of memory")
        return [[_raw(0, 0.9, [tag, 0, tag + 5, 5])] for tag in prepared]


def _stage_threads() -> list[threading.Thread]:
    return [thread for thread in threading.enumerate() if thread.name.startswith("stage-")]


def _run_detected(tags_and_flags, detector) -> tuple[list, list[BaseException]]:
    """iter_detected를 끝까지 돌려 (내준 것, 올라온 예외)를 돌려준다. 멈춰 서면 테스트가 실패한다."""
    flagged = ((SimpleNamespace(image=_screen(tag)), flag) for tag, flag in tags_and_flags)
    results: list = []
    raised: list[BaseException] = []

    def run() -> None:
        try:
            results.extend(iter_detected(flagged, SMALL_CROP, detector, BatchStats()))
        except Exception as error:  # noqa: BLE001 - 올라온 예외를 테스트가 본다
            raised.append(error)

    runner = threading.Thread(target=run, daemon=True)
    runner.start()
    runner.join(timeout=FINISH_WITHIN_SEC)
    assert not runner.is_alive()
    return results, raised


def test_frames_go_into_model_together_with_padded_square_size():
    detector = _FakeDetector()
    prepared = [prepare_frame(detector, _screen(tag), SMALL_CROP) for tag in (1, 2, 3, 4)]

    dets = detect_prepared(detector, prepared, SMALL_CROP, BatchStats())

    assert detector.call_sizes == [4]
    assert dets == [_dets_of(tag) for tag in (1, 2, 3, 4)]
    # 넘기는 크기는 분석 크롭(40×30)이 아니라 여백을 붙인 정사각형이다
    assert detector.image_sizes == [(40, 40)] * 4


def test_batch_is_halved_and_fed_again_when_out_of_memory():
    detector = _FakeDetector(capacity=2)
    prepared = [prepare_frame(detector, _screen(tag), SMALL_CROP) for tag in (1, 2, 3, 4)]
    stats = BatchStats()

    dets = detect_prepared(detector, prepared, SMALL_CROP, stats)

    assert detector.call_sizes == [4, 2, 2]
    assert dets == [_dets_of(tag) for tag in (1, 2, 3, 4)]
    assert stats.shrinks == 1
    assert stats.calls == {2: 2}  # 실패한 4장 호출은 세지 않는다
    assert detector.preprocessed == 4  # 다시 줄이지 않는다


def test_error_when_even_one_frame_does_not_fit():
    detector = _FakeDetector(capacity=0)
    prepared = [prepare_frame(detector, _screen(1), SMALL_CROP)]

    with pytest.raises(DetectError):
        detect_prepared(detector, prepared, SMALL_CROP, BatchStats())


def test_model_error_comes_up_as_is_and_leaves_no_thread():
    detector = _FakeDetector(error=ValueError("모델 오류"))

    # 대기열(32장)보다 많이 넣어, 읽는 스레드가 꽉 찬 대기열에서 기다리는 상황을 만든다
    results, raised = _run_detected([(tag, True) for tag in range(50)], detector)

    assert results == []
    assert [str(error) for error in raised] == ["모델 오류"]
    assert isinstance(raised[0], ValueError)
    assert detector.call_sizes == [4]  # 메모리 부족이 아니면 다시 넣지 않는다
    assert _stage_threads() == []


def test_order_is_kept_through_reader_thread_and_pool(timing_lines):
    detector = _FakeDetector()
    # 14장 가운데 1·4·7·10·13번째만 탐지한다 (30fps 영상의 10fps)
    flags = [(tag, tag % 3 == 1) for tag in range(1, 15)]

    results, raised = _run_detected(flags, detector)

    assert raised == []
    assert detector.call_sizes == [4, 1]
    assert [int(frame.image[10, 10, 0]) for frame, _ in results] == list(range(1, 15))
    assert [dets for _, dets in results] == [_dets_of(tag) if flag else None for tag, flag in flags]
    assert _stage_threads() == []
    # 처리 시간 기록: 모델 호출 줄의 장수 합과 줄이기 줄 수가 탐지한 프레임 수와 같다 (D-449)
    lines = timing_lines()
    assert [line["n"] for line in lines if line["name"] == "deid.model"] == [4, 1]
    assert sum(line["name"] == "deid.prepare" for line in lines) == 5
    assert sum(line["name"] == "deid.prepare_wait" for line in lines) == 2
    # 프레임 기다리기는 프레임 14장과 끝을 알리는 한 번이다
    assert sum(line["name"] == "deid.frame_wait" for line in lines) == 15
