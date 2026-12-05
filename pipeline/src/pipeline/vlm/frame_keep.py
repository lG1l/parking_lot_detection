"""탐지가 푼 프레임에서 VLM용 프레임을 꺼낸다 (06장 6.6 "프레임을 꺼내는 곳", D-435).

디코더가 분석 크롭 사각형으로 자른 조각을 줄이기 전에 한 벌(원본 크롭) 남겨 메모리에 쥐고,
후보가 확정되면 거기서 꺼낸다. 영상을 VLM용으로 한 번 더 풀지 않으려는 것이다.
원본 크롭은 비식별화하지 않은 화면이라 파일로 쓰지 않는다 (불변 조건 3).
"""

import threading

import numpy as np

from pipeline.candidates.s1_base.chunks import DECODER_COUNT, Chunk

# "VLM 프레임 보관 상한": 쥔 원본 크롭의 바이트 합이 이 값을 넘으면 오래된 것부터 버린다 (01장 1.6)
KEEP_LIMIT_BYTES = 4 * 1024**3
# "청크 대기 상한": 디코더가 풀어 두고 차례를 기다리는 원본 크롭의 바이트 합 (01장 1.6)
CHUNK_WAIT_LIMIT_BYTES = 4 * 1024**3

# 클립 끝 시각과 청크 경계가 같은지 볼 때 두는 여유 (초). 청크를 하나 더 풀어도 결과는 같다
_EDGE_TOL = 0.001


def waiting_chunk_count(
    chunk_bytes: int,
    limit_bytes: int = CHUNK_WAIT_LIMIT_BYTES,
    decoder_count: int = DECODER_COUNT,
) -> int:
    """풀고 있거나 풀어 둔 청크를 몇 개까지 둘지. chunk_bytes는 청크 하나의 원본 크롭 크기다.

    디코더 수를 넘기지 않는다. 청크 하나가 상한보다 커도 하나는 풀어야 영상이 나아간다.
    """
    return max(1, min(decoder_count, limit_bytes // chunk_bytes))


def chunks_over(chunks: list[Chunk], start_sec: float, end_sec: float) -> list[Chunk]:
    """클립의 시작~끝(둘 다 포함)에 프레임이 들 수 있는 청크를 순서대로 고른다.

    청크는 시작 시각을 포함하고 끝 시각을 포함하지 않는다. 마지막 청크는 끝이 없다.
    """
    return [
        chunk
        for chunk in chunks
        if chunk.start_sec <= end_sec + _EDGE_TOL
        and (chunk.end_sec is None or chunk.end_sec > start_sec)
    ]


class FrameKeep:
    """원본 크롭을 프레임 번호로 쥐는 보관함. 영상 하나에 하나 만든다.

    디코더 쪽 스레드가 넣고 판정 쪽 스레드가 버리고 꺼내므로 잠금을 쓴다.
    """

    def __init__(self, limit_bytes: int = KEEP_LIMIT_BYTES) -> None:
        self._limit_bytes = limit_bytes
        self._lock = threading.Lock()
        # 프레임 번호 → 원본 크롭. 넣은 순서(= 번호 순서)대로 들어 있어 맨 앞이 가장 오래된 것이다
        self._images: dict[int, np.ndarray] = {}
        self._bytes = 0
        # 프레임 번호 → 시각. 화면을 버려도 끝까지 둔다 (프레임을 고르고, 다시 풀 때 짝짓는 데 쓴다)
        self._times: list[float] = []
        # 안내 프레임을 만들 영상 첫 프레임. 상한에 넣지 않고 버리지 않는다
        self.first: np.ndarray | None = None

    def put(self, index: int, time_sec: float, image: np.ndarray) -> None:
        """프레임을 번호 순서대로 한 장씩 넣는다. 상한을 넘으면 가장 오래된 것부터 버린다."""
        with self._lock:
            if index == 0:
                self.first = image
            self._times.append(time_sec)
            self._images[index] = image
            self._bytes += image.nbytes
            while self._bytes > self._limit_bytes:
                self._drop_oldest()

    def drop_before(self, time_sec: float) -> None:
        """이 시각보다 앞의 프레임을 버린다."""
        with self._lock:
            while self._images and self._times[next(iter(self._images))] < time_sec:
                self._drop_oldest()

    def times(self) -> list[float]:
        """지금까지 넣은 프레임의 시각 목록 (프레임 번호 순)."""
        with self._lock:
            return list(self._times)

    def has_all(self, indexes: list[int]) -> bool:
        with self._lock:
            return all(index in self._images for index in indexes)

    def take(self, indexes: list[int]) -> list[np.ndarray]:
        """고른 프레임의 원본 크롭을 돌려준다. 보관함에서 빼지는 않는다 (이웃 클립이 겹칠 수 있다)."""
        with self._lock:
            return [self._images[index] for index in indexes]

    def _drop_oldest(self) -> None:
        index = next(iter(self._images))
        self._bytes -= self._images.pop(index).nbytes
