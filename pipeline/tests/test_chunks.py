import threading

import pytest

from pipeline.candidates.s1_base import chunks as chunks_module
from pipeline.candidates.s1_base import nvdec
from pipeline.candidates.s1_base.chunks import (
    Chunk,
    decode_chunk,
    iter_in_chunk_order,
    select_in_chunk,
    split_chunks,
)
from pipeline.candidates.s1_base.video import select_by_time

# 처리 시간 기록기를 연 채로 돌려, 계측 코드가 줄 만들기·쓰기까지 지나가게 한다 (D-449)
pytestmark = pytest.mark.usefixtures("timing_lines")

# 테스트에서 쓰는 찾아가기 여유 (초). 청크 시작보다 이만큼 앞의 프레임부터 디코더에 들어온다고 본다
SEEK_BACK = 2.0


def _select_by_chunks(times: list[float], duration_sec: float) -> list[int]:
    """청크마다 따로 고른 위치를 영상 전체의 위치로 바꿔 잇는다."""
    selected = []
    for chunk in split_chunks(duration_sec, chunk_sec=30):
        # 디코더는 청크 시작보다 조금 앞에서 읽기 시작한다
        first = next(
            (i for i, t in enumerate(times) if t >= chunk.start_sec - SEEK_BACK), len(times)
        )
        selected += [first + position for position in select_in_chunk(times[first:], chunk, fps=10)]
    return selected


def test_청크보다_짧은_영상은_청크_하나다():
    assert split_chunks(12, chunk_sec=30) == [Chunk(0, 0, None)]


def test_65초_영상은_청크_셋이고_마지막은_끝이_없다():
    assert split_chunks(65, chunk_sec=30) == [Chunk(0, 0, 30), Chunk(1, 30, 60), Chunk(2, 60, None)]


def test_고르지_않은_간격에서_청크별로_고른_것이_통째로_고른_것과_같다():
    # 간격이 0.029 ~ 0.041초로 들쭉날쭉한 70초 영상
    steps = [0.029, 0.041, 0.033, 0.037, 0.031]
    times = [0.0]
    while times[-1] < 70:
        times.append(times[-1] + steps[len(times) % len(steps)])
    assert _select_by_chunks(times, 70) == list(select_by_time(times, fps=10))


def test_경계_시각에_딱_놓인_프레임은_뒤_청크에서_한_번만_고른다():
    times = [i / 30 for i in range(30 * 65)]
    times[900] = 30.0  # 경계와 정확히 같은 시각
    selected = _select_by_chunks(times, 65)
    assert selected == list(select_by_time(times, fps=10))
    assert selected.count(900) == 1


def test_경계_바로_아래로_읽힌_프레임도_뒤_청크에서_한_번만_고른다():
    # 30.0초 프레임의 시각이 소수 오차로 29.9999995로 읽힌 경우
    times = [i / 30 for i in range(30 * 65)]
    times[900] = 29.9999995
    selected = _select_by_chunks(times, 65)
    assert selected == list(select_by_time(times, fps=10))
    assert selected.count(900) == 1


def test_경계를_넘는_긴_간격이_목표를_건너뛰어도_같다():
    # 29.85초 다음 프레임이 30.25초다. 목표 29.9·30.0·30.1·30.2를 한꺼번에 넘는다
    times = [i / 20 for i in range(598)] + [30.25 + i / 20 for i in range(200)]
    assert _select_by_chunks(times, 40) == list(select_by_time(times, fps=10))


def test_청크_0이_늦게_끝나도_청크_순서대로_나온다(timing_lines):
    chunks = split_chunks(65, chunk_sec=30)
    others_done = threading.Event()

    def fake_decode(chunk: Chunk):
        if chunk.index == 0:
            # 청크 1이 다 풀릴 때까지 청크 0을 붙잡아 둔다
            others_done.wait(timeout=5)
        yield f"{chunk.index}-a"
        yield f"{chunk.index}-b"
        if chunk.index == 1:
            others_done.set()

    result = list(iter_in_chunk_order(chunks, fake_decode, decoder_count=3))
    assert result == ["0-a", "0-b", "1-a", "1-b", "2-a", "2-b"]

    lines = timing_lines()
    decoded = {line["chunk"]: line["n"] for line in lines if line["name"] == "dec.chunk"}
    assert decoded == {0: 2, 1: 2, 2: 2}
    assert all(
        line["thread"].startswith("decoder-") for line in lines if line["name"] == "dec.chunk"
    )
    waited = [line["chunk"] for line in lines if line["name"] == "dec.order_wait"]
    assert waited == [0, 1, 2]
    assert "dec.slot_wait" in {line["name"] for line in lines}


def _fake_decoders(monkeypatch: pytest.MonkeyPatch) -> None:
    """두 디코더를 이름만 내는 가짜로 바꾼다."""
    monkeypatch.setattr(chunks_module, "_decode_chunk_cpu", lambda *args: iter(["cpu"]))
    monkeypatch.setattr(nvdec, "decode_chunk_nvdec", lambda *args: iter(["nvdec"]))


def test_APP_MODE가_없으면_CPU_디코더를_부른다(monkeypatch):
    _fake_decoders(monkeypatch)
    monkeypatch.delenv("APP_MODE", raising=False)
    assert list(decode_chunk("v.mp4", Chunk(0, 0, 30))) == ["cpu"]


def test_APP_MODE가_local이면_CPU_디코더를_부른다(monkeypatch):
    _fake_decoders(monkeypatch)
    monkeypatch.setenv("APP_MODE", "local")
    assert list(decode_chunk("v.mp4", Chunk(0, 0, 30))) == ["cpu"]


def test_APP_MODE가_aws이면_NVDEC_디코더를_부른다(monkeypatch):
    _fake_decoders(monkeypatch)
    monkeypatch.setenv("APP_MODE", "aws")
    assert list(decode_chunk("v.mp4", Chunk(0, 0, 30))) == ["nvdec"]


def test_NVDEC_디코더는_고르지_않은_간격에서도_select_in_chunk와_같은_프레임을_고른다(timing_lines):
    # 간격이 0.029 ~ 0.041초로 들쭉날쭉하고, 청크 시작 2초 앞부터 들어온다
    steps = [0.029, 0.041, 0.033, 0.037, 0.031]
    times = [28.0]
    while times[-1] < 61:
        times.append(times[-1] + steps[len(times) % len(steps)])
    chunk = Chunk(1, 30, 60)
    # 화면 자리에 시각을 그대로 싣는다. GPU에서 가져오는 단계는 그대로 넘긴다
    picked = list(nvdec.pick_frames([(t, t) for t in times], chunk, 10, lambda frame: frame))
    expected = [times[i] for i in select_in_chunk(times, chunk, fps=10)]
    assert picked == [(t, t) for t in expected]

    # 받은 프레임마다 dec.decode, 고른 프레임마다 dec.copy가 한 줄이다
    names = [line["name"] for line in timing_lines()]
    assert names.count("dec.copy") == len(picked)
    assert names.count("dec.decode") >= len(picked)
