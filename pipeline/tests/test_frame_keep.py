import numpy as np
import pytest

from pipeline.candidates.s1_base.chunks import split_chunks
from pipeline.vlm import frame_keep
from pipeline.vlm.call import CallError
from pipeline.vlm.frame_keep import (
    PATH_HELD,
    PATH_REDECODE,
    FrameKeep,
    FrameTaker,
    chunks_over,
    waiting_chunk_count,
)

# 처리 시간 기록기를 연 채로 돌린다 (D-449)
pytestmark = pytest.mark.usefixtures("timing_lines")

GB = 1024**3


def _image(index):
    """프레임마다 값이 다른 작은 원본 크롭."""
    return np.full((4, 6, 3), index, dtype=np.uint8)


def _keep(count, limit_bytes=GB):
    keep = FrameKeep(limit_bytes)
    images = [_image(i) for i in range(count)]
    for i, image in enumerate(images):
        keep.put(i, i / 10, image)
    return keep, images


@pytest.mark.parametrize(("chunk_bytes", "expected"), [(0.9 * GB, 3), (1.9 * GB, 2), (5 * GB, 1)])
def test_풀어_두는_청크_수는_청크_대기_상한을_청크_크기로_나눈_값이다(chunk_bytes, expected):
    assert waiting_chunk_count(int(chunk_bytes), limit_bytes=4 * GB, decoder_count=3) == expected


def test_하한보다_앞의_프레임은_버리고_나머지는_넣은_그대로_꺼낸다():
    keep, images = _keep(10)
    keep.drop_before(keep.times()[4])

    assert keep.take([3, 4]) is None
    for taken, image in zip(keep.take(list(range(4, 10))), images[4:], strict=True):
        assert taken is image
    # 안내 프레임을 만들 첫 프레임은 버리지 않는다
    assert keep.first is images[0]
    # 시각은 버린 프레임 것도 남아 있다
    assert len(keep.times()) == 10


def test_상한을_넘으면_오래된_프레임부터_버린다():
    keep, images = _keep(5, limit_bytes=3 * _image(0).nbytes)

    assert keep.take([2, 3, 4])[0] is images[2]
    # 앞 프레임을 고른 후보는 쥐는 경로로 꺼낼 수 없다
    assert keep.take([1, 2, 3]) is None
    assert keep.first is images[0]


@pytest.mark.parametrize(
    ("start_sec", "end_sec", "expected"),
    [
        (55.0, 62.5, [1, 2]),
        (30.0, 59.9, [1]),  # 30.0초 프레임은 청크 1의 것이다
        (55.0, 60.0, [1, 2]),  # 끝이 경계와 같으면 다음 청크의 첫 프레임이 든다
        (85.0, 95.0, [2, 3]),  # 마지막 청크는 끝 시각이 없다
    ],
)
def test_클립이_걸친_청크를_찾는다(start_sec, end_sec, expected):
    chunks = split_chunks(100.0, 30)
    assert [chunk.index for chunk in chunks_over(chunks, start_sec, end_sec)] == expected


FRAME = np.zeros((2, 2, 3), np.uint8)
# 0.0~0.9초 프레임 10장, 클립은 0.2~0.7초. 후보 구간이 없어 클립의 첫 프레임 한 장을 고른다
LINE = {"start_sec": 0.2, "end_sec": 0.7, "likely_moments": [], "motion_ranges": []}


@pytest.mark.parametrize(
    ("keep_from", "expected_path", "expected_value"),
    [(0.0, PATH_HELD, 2), (0.5, PATH_REDECODE, 99)],
)
def test_쥐고_있으면_거기서_꺼내고_없으면_넘겨받은_함수를_부를_때_다시_푼다(
    monkeypatch, keep_from, expected_path, expected_value
):
    asked = []

    def fake_redecode(video_path, crop_rect, start_sec, end_sec, times):
        asked.append((start_sec, end_sec, times))
        return [FRAME + 99 for _ in times]

    monkeypatch.setattr(frame_keep, "redecode_crops", fake_redecode)
    monkeypatch.setattr(frame_keep, "make_guide", lambda image, data, rect: image)
    keep = FrameKeep()
    for index in range(10):
        keep.put(index, index / 10, FRAME + index)
    got = []
    taker = FrameTaker(keep, "v.mp4", None, (0, 0, 2, 2), got.append)

    taker.on_keep_from(keep_from)
    taker.on_candidate(LINE)

    pending = got[0]
    assert (pending.number, pending.start_sec, pending.end_sec) == (1, 0.2, 0.7)
    assert (pending.path, pending.frame_count) == (expected_path, 1)
    # 후보가 확정될 때(추적 스레드)는 다시 풀지 않는다
    assert asked == []
    # 확정 뒤에 하한이 올라가 버려져도 잡아 둔 프레임은 그대로다
    taker.on_keep_from(1.0)

    frames = pending.make()

    assert [(f.time_sec, int(f.image[0, 0, 0])) for f in frames.frames] == [(0.2, expected_value)]
    assert asked == ([] if expected_path == PATH_HELD else [(0.2, 0.7, [0.2])])


def test_고른_프레임이_없는_후보는_확정될_때_오류를_낸다():
    # 영상이 클립 시작보다 먼저 끝났다: 넣은 프레임이 하나도 없다
    got = []
    taker = FrameTaker(FrameKeep(), "v.mp4", None, (0, 0, 2, 2), got.append)

    with pytest.raises(CallError):
        taker.on_candidate(LINE)
    assert got == []
