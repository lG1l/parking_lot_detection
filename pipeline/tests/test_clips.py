import pytest

from pipeline.deidentify.clips import (
    ClipError,
    check_first_frame_after_seek,
    clip_numbers_at,
    even_rect,
    read_ranges,
    seek_target,
)

# 프레임 시각이 1/30초 간격인 영상. 0~120초
TIMES = [k / 30 for k in range(3601)]


def test_폭이나_높이가_홀수이면_오른쪽_아래쪽에서_1픽셀_줄인다():
    # 925×520 → 924×520
    assert even_rect((655, 336, 1580, 856)) == (655, 336, 1579, 856)
    # 800×450은 이미 짝수라 그대로다
    assert even_rect((414, 334, 1214, 784)) == (414, 334, 1214, 784)
    # 925×521 → 924×520
    assert even_rect((0, 0, 925, 521)) == (0, 0, 924, 520)


def test_시작_시각_이상_끝_시각_미만인_프레임을_모두_넣는다():
    picked = [t for t in TIMES if clip_numbers_at(t, [(38.7, 50.5)])]
    # 38.7 = 1161/30부터 50.4667 = 1514/30까지 354장. 50.5 = 1515/30은 넣지 않는다
    assert picked[0] == pytest.approx(38.7)
    assert picked[-1] == pytest.approx(1514 / 30)
    assert len(picked) == 354


def test_겹친_클립은_둘_다에_넣고_영상이_먼저_끝나면_거기까지만_넣는다():
    overlapped = [(241.0, 271.0), (268.0, 281.0)]
    assert clip_numbers_at(269.0, overlapped) == [1, 2]
    assert clip_numbers_at(250.0, overlapped) == [1]
    assert clip_numbers_at(275.0, overlapped) == [2]

    # 영상은 120초에 끝난다. 클립 115~125에는 115.0~120.0초의 151장만 들어간다
    picked = [t for t in TIMES if clip_numbers_at(t, [(115.0, 125.0)])]
    assert picked[0] == pytest.approx(115.0)
    assert picked[-1] == pytest.approx(120.0)
    assert len(picked) == 151


def test_읽을_구간은_겹치거나_맞닿는_클립을_합치고_시작순으로_놓는다():
    assert read_ranges([(10, 20), (15, 25)]) == [(10, 25)]
    assert read_ranges([(10, 20), (20, 30)]) == [(10, 30)]
    assert read_ranges([(10, 30), (12, 15)]) == [(10, 30)]
    # 순서가 뒤섞인 클립. 받은 목록은 바뀌지 않아 클립 번호가 그대로다
    clips = [(73.3, 83.3), (38.7, 50.6)]
    assert read_ranges(clips) == [(38.7, 50.6), (73.3, 83.3)]
    assert clips == [(73.3, 83.3), (38.7, 50.6)]
    assert clip_numbers_at(75.0, clips) == [1]


def test_건너뛸_시각이_지금까지_읽은_자리보다_뒤일_때만_건너뛴다():
    assert seek_target(0.0, 38.7) == pytest.approx(36.7)
    assert seek_target(0.0, 1.5) is None  # −0.5초는 처음보다 앞이다
    assert seek_target(0.0, 0.0) is None
    assert seek_target(50.6, 73.3) == pytest.approx(71.3)
    assert seek_target(50.6, 52.0) is None  # 50.0초는 이미 지났다


def test_건너뛴_뒤_첫_프레임이_구간_시작보다_앞이_아니면_오류다():
    check_first_frame_after_seek(36.71, 38.7)
    with pytest.raises(ClipError):
        check_first_frame_after_seek(38.7, 38.7)
    with pytest.raises(ClipError):
        check_first_frame_after_seek(38.74, 38.7)


def test_읽을_구간_안의_프레임은_어느_클립에든_드는_프레임과_같다():
    clips = [(10, 20), (20, 30), (25, 40)]
    in_clips = [t for t in TIMES if clip_numbers_at(t, clips)]
    in_ranges = [t for t in TIMES if clip_numbers_at(t, read_ranges(clips))]
    # 10초 이상 40초 미만. 30장 × 30초
    assert in_ranges == in_clips
    assert len(in_clips) == 900
