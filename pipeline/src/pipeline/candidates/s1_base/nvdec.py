"""청크 하나를 GPU의 하드웨어 디코더(NVDEC)로 푼다. APP_MODE=aws에서 decode_chunk가 부른다.

약속은 CPU 디코더(chunks.decode_chunk)와 같다: 청크의 분석 프레임을 (시각, BGR 화면)으로
시각 순서대로 내주고, 시각은 CPU 디코더가 내는 값과 같다. 고르는 규칙도 select_in_chunk 그대로다.
라이브러리(PyNvVideoCodec)와 torch는 함수 안에서만 불러온다. 맥·CI에서는 이 모듈을 불러와도 쓰지 않는다.
"""

from collections.abc import Callable, Iterable, Iterator
from itertools import chain
from typing import Any

from pipeline.candidates.s1_base.chunks import _SEEK_BACK_SEC, Chunk, select_in_chunk
from pipeline.candidates.s1_base.video import _TIME_EPS, SAMPLING_FPS
from pipeline.timing import record


def decode_chunk_nvdec(
    path: str,
    chunk: Chunk,
    fps: float = SAMPLING_FPS,
    transform: Callable[[Any], Any] | None = None,
) -> Iterator[tuple[float, Any]]:
    """청크 하나를 NVDEC으로 풀어 (시각, 화면)을 차례로 내준다. 인자·결과는 decode_chunk와 같다."""
    yield from pick_frames(_decode_from_before(path, chunk), chunk, fps, _to_bgr, transform)


def pick_frames(
    frames: Iterable[tuple[float, Any]],
    chunk: Chunk,
    fps: float,
    to_bgr: Callable[[Any], Any],
    transform: Callable[[Any], Any] | None = None,
) -> Iterator[tuple[float, Any]]:
    """(시각, GPU 프레임) 줄에서 분석 프레임만 골라 CPU 화면으로 가져온다. 라이브러리 없이도 돈다.

    고르지 않은 프레임은 GPU에 둔 채 버린다. 1080p 한 장이 약 6MB라 전부 가져오면 느리다.
    """
    current: tuple[float, Any] | None = None

    def times() -> Iterator[float]:
        nonlocal current
        # GPU 프레임 하나를 받는 시간이다. 청크의 첫 번째에는 열기·찾아가기가 들어 있다 (D-449)
        for current in record.each("dec.decode", frames):
            yield current[0]

    # select_in_chunk가 위치를 내준 순간 current는 그 위치의 프레임이다 (decode_chunk와 같은 읽기 순서)
    for _ in select_in_chunk(times(), chunk, fps):
        assert current is not None
        time_sec, frame = current
        with record.span("dec.copy"):
            image = to_bgr(frame)
        yield time_sec, image if transform is None else transform(image)


def _decode_from_before(path: str, chunk: Chunk) -> Iterator[tuple[float, Any]]:
    """청크 시작보다 앞의 키프레임부터 풀어 (시각, GPU 프레임)을 화면 순서대로 내준다."""
    import PyNvVideoCodec as nvc

    # 청크마다 따로 연다. 디코더 하나는 한 스레드만 쓴다
    demuxer = nvc.CreateDemuxer(path)
    decoder = nvc.CreateDecoder(
        gpuid=0,
        codec=demuxer.GetNvCodecId(),
        usedevicememory=True,
        outputColorType=nvc.OutputColorType.RGB,
    )
    time_base = demuxer.GetTimebaseNum() / demuxer.GetTimebaseDen()
    packets: Iterable[Any] = demuxer
    if chunk.index > 0:
        # Seek는 초가 아니라 프레임 순번을 받고, 그 순번 앞의 키프레임에 선다.
        # 순번은 실제 프레임 시각으로 찾는다. 초 × 평균 fps로 구하면 fps가 바뀌는 영상에서
        # 청크 시작보다 뒤에 서서 첫 프레임을 놓친다
        target = chunk.start_sec - _SEEK_BACK_SEC
        index = nvc.SimpleDecoder(path, gpu_id=0).get_index_from_time_in_seconds(target)
        # 돌려준 첫 패킷(키프레임)도 풀어야 하므로 앞에 붙인다
        packets = chain([demuxer.Seek(index)], demuxer)
    first = True
    for packet in packets:
        for frame in decoder.Decode(packet):
            # CPU 디코더(cv2)는 밀리초로 바꾼 뒤 1000으로 나눈다. 같은 순서로 계산해야 끝자리까지 같다
            t = frame.getPTS() * time_base * 1000 / 1000
            if first and chunk.index > 0 and t + _TIME_EPS >= chunk.start_sec:
                # 찾아간 자리가 청크 시작보다 뒤면 청크의 첫 프레임을 놓쳤을 수 있다
                raise RuntimeError(
                    f"청크 {chunk.index}: 찾아간 뒤 처음 푼 프레임({t:.3f}초)이 "
                    f"청크 시작({chunk.start_sec}초)보다 앞이 아닙니다"
                )
            first = False
            yield t, frame


def _to_bgr(frame: Any) -> Any:
    """GPU의 RGB 프레임을 CPU의 BGR numpy 배열(높이, 너비, 3, uint8)로 가져온다."""
    import torch

    rgb = torch.from_dlpack(frame)
    return rgb[..., [2, 1, 0]].contiguous().cpu().numpy()
