import numpy as np
import pytest

from pipeline.vlm.frames import (
    JPEG_QUALITY,
    JPEG_QUALITY_LARGE,
    jpeg_quality,
    pick_frames,
    to_crop_bbox,
    to_crop_point,
)

# 분석 프레임의 실제 시각은 k/10보다 조금 뒤다. 0~120초
TIMES = [k / 10 + 0.005 for k in range(1201)]


def _candidate(start_sec, end_sec, motion_ranges=(), moments=()):
    """후보 목록의 한 줄 (04장 4.8)."""
    return {
        "start_sec": start_sec,
        "end_sec": end_sec,
        "track_ids": [1],
        "motion_ranges": [list(r) for r in motion_ranges],
        "likely_moments": [{"track_id": 1, "at_sec": m} for m in moments],
    }


def _picked(times, candidate):
    return [times[i] for i in pick_frames(times, candidate)]


def test_유력_시점_앞뒤는_3장마다_후보_구간은_1초마다_나머지는_2초마다_고른다():
    candidate = _candidate(38.7, 50.5, motion_ranges=[(42.0, 46.0)], moments=[44.0])
    expected = [
        38.705,  # 일반 구간: 클립 첫 프레임부터 2초마다
        40.705,
        42.005,  # 후보 구간: 구간 첫 프레임부터 1초마다. 다음 목표 43.005는 유력 시점 앞뒤에 든다
        43.105,  # 유력 시점 앞뒤 1초: 유력 시점 프레임 44.005에 맞춰 3장마다
        43.405,
        43.705,
        44.005,
        44.305,
        44.605,
        44.905,
        45.005,  # 유력 시점 앞뒤가 끝난 뒤의 후보 구간
        46.005,  # 일반 구간
        48.005,
        50.005,
    ]
    assert _picked(TIMES, candidate) == pytest.approx(expected)


def test_유력_시점이_없으면_후보_구간과_일반_구간만_있다():
    candidate = _candidate(60.0, 70.0, motion_ranges=[(63.0, 66.0)])
    # 클립의 끝 시각 70.0은 포함하지만 그 시각의 분석 프레임은 70.005라 들지 않는다
    expected = [60.005, 62.005, 63.005, 64.005, 65.005, 66.005, 68.005]
    assert _picked(TIMES, candidate) == pytest.approx(expected)


def test_가까운_유력_시점_둘은_한_조각으로_묶어_앞_시점에_맞춘다():
    candidate = _candidate(40.0, 50.0, motion_ranges=[(40.0, 50.0)], moments=[44.0, 44.5])
    picked = _picked(TIMES, candidate)
    # 43.005~45.505가 한 조각이고 44.005에 맞춘 3장 간격이다. 뒤 시점의 프레임 44.505는 간격에서 빠진다
    dense = [t for t in picked if 43.0 < t < 45.6]
    assert dense == pytest.approx([43.105 + 0.3 * i for i in range(9)])
    assert 44.505 not in [round(t, 3) for t in picked]


def test_프레임이_빠졌거나_영상이_먼저_끝나면_있는_프레임만_고른다():
    candidate = _candidate(60.0, 70.0, motion_ranges=[(63.0, 66.0)])
    dropped = [t for t in TIMES if abs(t - 64.005) > 1e-6]
    # 64.005가 없으면 목표 64.005 이상인 첫 프레임은 64.105다
    assert _picked(dropped, candidate)[3] == pytest.approx(64.105)

    short = [t for t in TIMES if t < 63.5]
    assert _picked(short, candidate) == pytest.approx([60.005, 62.005, 63.005])
    assert pick_frames([t for t in TIMES if t < 59.0], candidate) == []


def test_원본_좌표를_크롭_안_좌표로_바꾼다():
    crop_rect = (470, 232, 1765, 960)
    assert to_crop_bbox((864, 592, 1027, 659), crop_rect) == (394, 360, 557, 427)
    assert to_crop_point((732, 723), crop_rect) == (262, 491)


def test_긴_변이_640을_넘는_사진만_낮은_품질로_압축한다():
    def image(width, height):
        return np.zeros((height, width, 3), dtype=np.uint8)

    assert jpeg_quality(image(641, 360)) == JPEG_QUALITY_LARGE
    assert jpeg_quality(image(360, 641)) == JPEG_QUALITY_LARGE  # 세로가 긴 사진도 긴 변으로 본다
    assert jpeg_quality(image(640, 360)) == JPEG_QUALITY  # 640은 넘지 않은 것이다
    assert jpeg_quality(image(320, 180)) == JPEG_QUALITY
