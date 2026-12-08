import queue
import threading

import pytest

from pipeline.candidates.s3_tracks.track_preview import (
    _DONE,
    FrameWork,
    YoloBatchStats,
    _Reader,
    _yolo_stage,
)

# 기록기를 연 채로 돌려 계측 코드가 줄 쓰기까지 지나가게 한다 (D-449)
pytestmark = pytest.mark.usefixtures("timing_lines")


def _work(frame_ids: list[int]) -> FrameWork:
    """돌릴 프레임만 채운 기록. 프레임 자리에는 그림 대신 번호를 넣어 어느 결과가 붙었는지 본다."""
    return FrameWork(
        time_sec=0.0,
        small=None,
        changed=None,
        blobs=[],
        pixels=None,
        roi_motion=False,
        stable=True,
        to_run=[(0.0, frame_id) for frame_id in frame_ids],
        new_range=False,
    )


def _run(works: list[FrameWork]) -> tuple[list[FrameWork], list[int], YoloBatchStats]:
    """기록이 모두 쌓여 있는 대기열로 YOLO 단계를 돌려 (나온 기록, 호출마다의 장수, 통계)를 얻는다."""
    source: queue.Queue = queue.Queue()
    for work in works:
        source.put(work)
    source.put(_DONE)
    batch_sizes: list[int] = []

    def fake_model(images: list[int]) -> list[str]:
        batch_sizes.append(len(images))
        return [f"결과-{image}" for image in images]

    stats = YoloBatchStats()
    out = list(_yolo_stage(_Reader(source, threading.Event()), fake_model, stats))
    return out, batch_sizes, stats


def _expected(work: FrameWork) -> list[str]:
    return [f"결과-{frame_id}" for _, frame_id in work.to_run]


def test_상한보다_많은_기록_하나는_상한_크기로_잘라_부른다(timing_lines):
    # 거슬러 돌릴 40장 + 지금 프레임 1장
    works = [_work(list(range(41)))]
    out, batch_sizes, stats = _run(works)
    assert batch_sizes == [16, 16, 9]
    # 모델 호출마다 구간 한 줄이고 n은 묶은 장수다
    calls = [line["n"] for line in timing_lines() if line["name"] == "yolo.call"]
    assert calls == batch_sizes
    assert out[0].detections == _expected(works[0])
    assert (stats.calls, stats.max_batch, stats.merged_calls) == (3, 16, 0)


def test_쌓여_있는_1장짜리_기록_30개는_16장_한_번_뒤_나머지를_부른다():
    works = [_work([n]) for n in range(30)]
    out, batch_sizes, stats = _run(works)
    assert batch_sizes == [16, 14]
    assert out == works
    assert all(work.detections == _expected(work) for work in out)
    assert (stats.calls, stats.max_batch, stats.merged_calls) == (2, 16, 2)


def test_자른_조각이_기록_경계를_걸쳐도_프레임마다_제_결과가_붙는다():
    # 1장짜리 15개 뒤에 100장짜리 하나. 첫 호출이 두 기록의 프레임을 같이 담는다
    works = [_work([n]) for n in range(15)] + [_work(list(range(100, 200)))]
    out, batch_sizes, _ = _run(works)
    assert batch_sizes == [16] * 7 + [3]
    assert out == works
    assert all(work.detections == _expected(work) for work in out)


def test_꺼진_기록은_모델을_부르지_않고_순서_그대로_넘긴다():
    works = [_work([]), _work([1]), _work([]), _work([2]), _work([])]
    out, batch_sizes, _ = _run(works)
    assert out == works
    assert batch_sizes == [2]
    assert [work.detections for work in out] == [[], ["결과-1"], [], ["결과-2"], []]


def test_쌓인_것이_없으면_기다리지_않고_1장으로_부른다():
    source: queue.Queue = queue.Queue()
    reader = _Reader(source, threading.Event())
    batch_sizes: list[int] = []

    def fake_model(images: list[int]) -> list[str]:
        batch_sizes.append(len(images))
        return ["결과"] * len(images)

    stage = _yolo_stage(reader, fake_model, YoloBatchStats())
    source.put(_work([1]))
    # 다음 기록은 아직 오지 않았다. 그래도 첫 기록이 바로 나와야 한다
    assert next(stage).detections == ["결과"]
    assert batch_sizes == [1]
