import threading

import pytest

from pipeline.candidates.s3_tracks.track_preview import run_stages

# 스레드가 이 시간 안에 끝나지 않으면 멈춰 선 것으로 본다 (초)
FINISH_WITHIN_SEC = 5


def _stage_threads() -> list[threading.Thread]:
    return [thread for thread in threading.enumerate() if thread.name.startswith("stage-")]


def test_단계를_거쳐도_순서가_그대로다():
    def double(items):
        for item in items:
            yield item * 2

    def add_one(items):
        for item in items:
            yield item + 1

    assert list(run_stages(range(100), [double, add_one])) == [n * 2 + 1 for n in range(100)]
    assert _stage_threads() == []


def test_가운데_단계가_예외를_내면_멈춰_서지_않고_그_예외로_끝난다():
    def passing(items):
        yield from items

    def failing(items):
        for count, item in enumerate(items, start=1):
            if count == 3:
                raise ValueError("세 번째 기록")
            yield item

    raised: list[BaseException] = []

    def run() -> None:
        try:
            # 대기열보다 훨씬 많이 넣어, 앞 단계가 꽉 찬 대기열에서 기다리는 상황을 만든다
            list(run_stages(range(1000), [passing, failing, passing]))
        except ValueError as error:
            raised.append(error)

    runner = threading.Thread(target=run, daemon=True)
    runner.start()
    runner.join(timeout=FINISH_WITHIN_SEC)

    assert not runner.is_alive()
    assert len(raised) == 1
    assert str(raised[0]) == "세 번째 기록"
    assert _stage_threads() == []


def test_받는_쪽이_중간에_그만둬도_단계_스레드가_끝난다():
    results = run_stages(range(1000), [lambda items: (item for item in items)])
    assert next(results) == 0
    results.close()
    assert _stage_threads() == []


def test_source가_예외를_내도_그_예외가_올라온다():
    def broken():
        yield 1
        raise FileNotFoundError("영상을 열 수 없습니다")

    with pytest.raises(FileNotFoundError):
        list(run_stages(broken(), [lambda items: (item for item in items)]))
