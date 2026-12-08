"""영상을 청크로 나눠 디코더 여러 개가 동시에 풀고, 분석 프레임을 청크 순서대로 내준다 (D-76, D-427).

청크는 디코딩에만 쓰는 시간 구간이다. 탐지·추적은 여기서 나온 프레임을 한 줄로 받는다.
디코더의 약속: 청크 하나(시작·끝 시각)를 받아 분석 프레임을 원본 시각과 함께 순서대로 내놓는다.
"""

import math
import os
import threading
from collections.abc import Callable, Iterable, Iterator
from dataclasses import dataclass
from typing import Any

import cv2

from pipeline.candidates.s1_base.video import _TIME_EPS, SAMPLING_FPS, AnalysisFrame
from pipeline.timing import record

# 01장 1.6 "디코딩 청크 길이" (초, 시작값). 샘플링 간격의 배수여야 경계가 분석 프레임 목표와 맞는다
CHUNK_SEC = 30
# 01장 1.6 "디코더 수" (시작값). 청크를 동시에 푸는 스레드 수
DECODER_COUNT = 3

# 청크 시작보다 이만큼 앞으로 찾아가 읽기 시작한다 (초).
# OpenCV는 시각을 프레임 번호로 바꿔 찾아가는데, 프레임 간격이 고르지 않은 영상은
# 그 번호가 실제 시각과 어긋난다. 청크의 첫 프레임을 놓치지 않으려고 넉넉히 앞에서 시작한다.
_SEEK_BACK_SEC = 2.0


@dataclass
class Chunk:
    index: int  # 청크 번호 (0부터)
    start_sec: float  # 시작 시각 (이 시각 이상인 프레임부터 이 청크 것)
    end_sec: (
        float | None
    )  # 끝 시각 (이 시각 이상이면 다음 청크 것). 마지막 청크는 None = 영상 끝까지


def split_chunks(duration_sec: float, chunk_sec: float = CHUNK_SEC) -> list[Chunk]:
    """영상 길이를 청크 길이로 자른다.

    마지막 청크는 끝 시각을 두지 않는다. 파일에 적힌 길이가 실제보다 짧아도 끝 프레임을 잃지 않게 한다.
    """
    count = max(1, math.ceil(duration_sec / chunk_sec))
    chunks = []
    for c in range(count):
        end = None if c == count - 1 else (c + 1) * chunk_sec
        chunks.append(Chunk(c, c * chunk_sec, end))
    return chunks


def video_duration_sec(path: str) -> float:
    """파일에 적힌 영상 길이(초). 청크를 몇 개로 나눌지 정하는 데만 쓴다."""
    cap = cv2.VideoCapture(path)
    if not cap.isOpened():
        raise FileNotFoundError(f"영상을 열 수 없습니다: {path}")
    try:
        native_fps = cap.get(cv2.CAP_PROP_FPS)
        frame_count = cap.get(cv2.CAP_PROP_FRAME_COUNT)
    finally:
        cap.release()
    return frame_count / native_fps if native_fps > 0 else 0.0


def select_in_chunk(
    frame_times: Iterable[float], chunk: Chunk, fps: float = SAMPLING_FPS
) -> Iterator[int]:
    """청크 앞쪽부터 읽은 프레임 시각 목록에서, 이 청크의 분석 프레임 위치(0부터)를 차례로 고른다.

    규칙은 select_by_time과 같다 (k번째 분석 프레임 = 시각이 k / fps 이상인 첫 프레임).
    다만 목표 번호를 청크 시작 시각의 번호에서 시작한다. 이렇게 하면 청크별로 고른 것을
    이은 결과가 영상을 통째로 고른 결과와 같다: 경계 직전까지 고른 뒤의 다음 목표는 언제나
    경계의 번호 이하이고, 경계 뒤 첫 프레임은 어느 쪽에서나 골라지기 때문이다.
    """
    next_k = round(chunk.start_sec * fps)
    for position, t in enumerate(frame_times):
        # 시각 비교는 모두 select_by_time과 같은 여유를 더한 값으로 한다.
        # 30.0초 프레임이 29.9999995로 읽혀도 앞 청크와 뒤 청크가 같은 쪽으로 판단해야 겹치지 않는다.
        shifted = t + _TIME_EPS
        if shifted < chunk.start_sec:
            continue  # 찾아간 자리부터 청크 시작 전까지의 프레임은 버린다
        if chunk.end_sec is not None and shifted >= chunk.end_sec:
            return  # 다음 청크의 프레임이다
        if shifted >= next_k / fps:
            yield position
            # 프레임 간격이 목표 간격보다 길어 목표를 건너뛰었으면 같이 넘긴다
            next_k = int(shifted * fps) + 1


def _grab_times_after_seek(cap: cv2.VideoCapture, chunk: Chunk) -> Iterator[float]:
    """프레임을 하나씩 넘기며 그 시각(초)을 내준다. 첫 청크가 아니면 처음 읽은 프레임이 청크 시작보다 앞인지 본다."""
    first = True
    while cap.grab():
        t = cap.get(cv2.CAP_PROP_POS_MSEC) / 1000.0
        if first and chunk.index > 0 and t + _TIME_EPS >= chunk.start_sec:
            # 찾아간 자리가 청크 시작보다 뒤면 청크의 첫 프레임을 놓쳤을 수 있다
            raise RuntimeError(
                f"청크 {chunk.index}: 찾아간 뒤 처음 읽은 프레임({t:.3f}초)이 청크 시작({chunk.start_sec}초)보다 앞이 아닙니다"
            )
        first = False
        yield t


def decode_chunk(
    path: str,
    chunk: Chunk,
    fps: float = SAMPLING_FPS,
    transform: Callable[[Any], Any] | None = None,
) -> Iterator[tuple[float, Any]]:
    """청크 하나를 풀어 (시각, 화면)을 차례로 내준다.

    APP_MODE=aws이면 GPU의 NVDEC으로, 그 밖에는 CPU(cv2)로 푼다. 부를 때마다 APP_MODE를 읽는다.
    NVDEC이 실패하면 CPU로 넘기지 않고 오류를 그대로 올린다.
    """
    if os.environ.get("APP_MODE") == "aws":
        from pipeline.candidates.s1_base import nvdec

        return nvdec.decode_chunk_nvdec(path, chunk, fps, transform)
    return _decode_chunk_cpu(path, chunk, fps, transform)


def _decode_chunk_cpu(
    path: str,
    chunk: Chunk,
    fps: float = SAMPLING_FPS,
    transform: Callable[[Any], Any] | None = None,
) -> Iterator[tuple[float, Any]]:
    """청크 하나를 CPU(cv2.VideoCapture)로 풀어 (시각, 화면)을 차례로 내준다.

    transform을 주면 프레임을 풀자마자 적용한 결과를 화면 자리에 싣는다.
    탐지는 여기서 분석 크롭으로 잘라 줄인다. 원본 1080p를 들고 차례를 기다리면 청크 하나가 약 1.9GB이기 때문이다.
    """
    # 청크마다 영상을 따로 연다. VideoCapture 하나는 한 스레드만 쓴다.
    cap = cv2.VideoCapture(path)
    if not cap.isOpened():
        raise FileNotFoundError(f"영상을 열 수 없습니다: {path}")
    try:
        if chunk.index > 0:
            # 그 시각 근처로 찾아간다(시크). 압축 영상은 키프레임에서만 풀기 시작할 수 있어
            # 라이브러리가 앞쪽 키프레임부터 풀어 온다.
            cap.set(cv2.CAP_PROP_POS_MSEC, (chunk.start_sec - _SEEK_BACK_SEC) * 1000.0)
        # select_in_chunk가 프레임을 고른 순간 cap은 그 프레임에 멈춰 있다 (iter_analysis_frames와 같은 읽기 순서)
        for _ in select_in_chunk(_grab_times_after_seek(cap, chunk), chunk, fps):
            ok, image = cap.retrieve()
            if not ok:
                break
            time_sec = cap.get(cv2.CAP_PROP_POS_MSEC) / 1000.0
            yield time_sec, image if transform is None else transform(image)
    finally:
        cap.release()


def iter_in_chunk_order(
    chunks: list[Chunk],
    decode: Callable[[Chunk], Iterable[Any]],
    decoder_count: int = DECODER_COUNT,
) -> Iterator[Any]:
    """디코더 스레드 여러 개가 청크를 나눠 풀고, 푼 것을 청크 번호 순서대로 내준다.

    청크 1이 청크 0보다 먼저 끝나도 청크 0의 것이 다 나간 뒤에 나간다.
    """
    lock = threading.Condition()
    done: dict[int, list[Any]] = {}  # 다 풀고 차례를 기다리는 청크
    errors: list[BaseException] = []
    stop = threading.Event()
    next_index = 0
    # 풀고 있거나 풀어 둔 청크는 디코더 수를 넘지 않게 한다.
    # 청크를 전부 한꺼번에 맡기면 긴 영상의 프레임이 모두 메모리에 쌓인다.
    slots = threading.Semaphore(decoder_count)

    def work() -> None:
        nonlocal next_index
        while True:
            with record.span("dec.slot_wait"):
                slots.acquire()
            with lock:
                if stop.is_set() or next_index >= len(chunks):
                    return
                chunk = chunks[next_index]
                next_index += 1
            try:
                items = []
                with record.span("dec.chunk", chunk=chunk.index) as keys:
                    for item in decode(chunk):
                        if stop.is_set():
                            return
                        items.append(item)
                    keys["n"] = len(items)
            except BaseException as error:  # noqa: BLE001 - 받는 쪽 스레드에서 그대로 다시 올린다
                with lock:
                    errors.append(error)
                    lock.notify_all()
                return
            with lock:
                done[chunk.index] = items
                lock.notify_all()

    threads = [
        threading.Thread(target=work, name=f"decoder-{i}", daemon=True)
        for i in range(decoder_count)
    ]
    for thread in threads:
        thread.start()
    try:
        for index in range(len(chunks)):
            with lock:
                # 이 기다림을 따로 적지 않으면 받는 스레드가 내내 일한 것으로 보인다 (D-449)
                with record.span("dec.order_wait", chunk=index):
                    while index not in done and not errors:
                        lock.wait()
                if errors:
                    raise errors[0]
                items = done.pop(index)
            yield from items
            del items
            slots.release()  # 이 청크를 다 내보냈으니 디코더가 다음 청크를 집어도 된다
    finally:
        # 다 끝났거나, 오류가 났거나, 받는 쪽이 중간에 그만뒀다. 기다리는 디코더를 깨워 끝낸다
        stop.set()
        for _ in threads:
            slots.release()
        for thread in threads:
            thread.join()


def iter_chunked_frames(
    path: str,
    fps: float = SAMPLING_FPS,
    transform: Callable[[Any], Any] | None = None,
    chunk_sec: float = CHUNK_SEC,
    decoder_count: int = DECODER_COUNT,
) -> Iterator[AnalysisFrame]:
    """영상의 분석 프레임을 처음부터 끝까지 순서대로 내준다. iter_analysis_frames와 같은 프레임·시각이 나온다."""
    chunks = split_chunks(video_duration_sec(path), chunk_sec)
    decoded = iter_in_chunk_order(
        chunks, lambda chunk: decode_chunk(path, chunk, fps, transform), decoder_count
    )
    for index, (time_sec, image) in enumerate(decoded):
        yield AnalysisFrame(index, time_sec, image)


def _compare_with_plain_read(path: str) -> None:
    """확인 명령: 청크 디코더와 기존 iter_analysis_frames가 같은 프레임을 내는지 견줘 찍는다. 파일은 쓰지 않는다."""
    import hashlib
    from itertools import zip_longest

    from pipeline.candidates.s1_base.video import iter_analysis_frames

    def digest(image: Any) -> bytes:
        # 화면을 통째로 들고 견주면 메모리가 크다. 픽셀 전체의 해시로 견준다 (한 픽셀만 달라도 달라진다)
        return hashlib.blake2b(image.tobytes(), digest_size=16).digest()

    if os.environ.get("APP_MODE") == "aws":
        _compare_nvdec_with_plain_read(path, digest)
        return
    chunk_count = len(split_chunks(video_duration_sec(path)))
    chunked_count = plain_count = time_diff = image_diff = 0
    examples = []
    pairs = zip_longest(iter_chunked_frames(path, transform=digest), iter_analysis_frames(path))
    for order, (chunked, plain) in enumerate(pairs):
        chunked_count += chunked is not None
        plain_count += plain is not None
        if chunked is None or plain is None:
            continue
        time_differs = chunked.time_sec != plain.time_sec
        image_differs = chunked.image != digest(plain.image)
        time_diff += time_differs
        image_diff += image_differs
        if (time_differs or image_differs) and len(examples) < 5:
            chunk_index = int((plain.time_sec + _TIME_EPS) // CHUNK_SEC)
            examples.append(
                f"  청크 {chunk_index}, 순번 {order}: 청크 디코더 {chunked.time_sec:.6f}초 / 기존 {plain.time_sec:.6f}초"
                f"{' (화면 다름)' if image_differs else ''}"
            )
    same = "같음" if chunked_count == plain_count else "다름"
    print(f"청크 {chunk_count}개 (청크 길이 {CHUNK_SEC}초, 디코더 {DECODER_COUNT}개)")
    print(f"분석 프레임 수: 청크 디코더 {chunked_count}장 / 기존 {plain_count}장 → {same}")
    print(f"시각이 다른 프레임 {time_diff}장, 화면이 다른 프레임 {image_diff}장")
    if examples:
        print("처음 다른 것:")
        print("\n".join(examples))


def _compare_nvdec_with_plain_read(path: str, digest: Callable[[Any], bytes]) -> None:
    """NVDEC 청크 디코더를 기존 iter_analysis_frames(CPU)와 견준다. 화면은 쌓지 않고 합과 최댓값만 센다.

    NVDEC과 CPU는 색 변환이 조금 달라 화면 해시가 같을 수 없다. 그래서 픽셀 차이를 숫자로 찍고,
    같은 청크를 두 번 풀어 NVDEC끼리는 똑같은지 따로 본다.
    """
    from itertools import zip_longest

    import numpy as np

    from pipeline.candidates.s1_base.video import iter_analysis_frames

    chunks = split_chunks(video_duration_sec(path))
    chunked_count = plain_count = pixel_count = 0
    time_diff_max = 0.0
    diff_sum = np.zeros(3, dtype=np.int64)  # B, G, R 순서
    diff_max = np.zeros(3, dtype=np.int64)
    for chunked, plain in zip_longest(iter_chunked_frames(path), iter_analysis_frames(path)):
        chunked_count += chunked is not None
        plain_count += plain is not None
        if chunked is None or plain is None:
            continue
        time_diff_max = max(time_diff_max, abs(chunked.time_sec - plain.time_sec))
        diff = np.abs(chunked.image.astype(np.int16) - plain.image.astype(np.int16))
        diff_sum += diff.sum(axis=(0, 1))
        diff_max = np.maximum(diff_max, diff.max(axis=(0, 1)))
        pixel_count += diff.shape[0] * diff.shape[1]
    same = "같음" if chunked_count == plain_count else "다름"
    means = [round(float(total) / max(pixel_count, 1), 3) for total in diff_sum]
    print(f"청크 {len(chunks)}개 (청크 길이 {CHUNK_SEC}초, 디코더 {DECODER_COUNT}개, NVDEC)")
    print(f"분석 프레임 수: 청크 디코더 {chunked_count}장 / 기존 {plain_count}장 → {same}")
    print(f"같은 순번 프레임의 시각 차이 최대: {time_diff_max:.9f}초 (기준 0.001초 이하)")
    print(f"픽셀 차이 B/G/R 평균 {means}, 최대 {diff_max.tolist()}")

    for chunk in (chunks[len(chunks) // 2], chunks[-1]):
        first = list(decode_chunk(path, chunk, transform=digest))
        second = list(decode_chunk(path, chunk, transform=digest))
        # 장 수가 다르면 남는 장은 시각·화면 모두 다른 것으로 센다
        extra = abs(len(first) - len(second))
        time_diff = sum(a[0] != b[0] for a, b in zip(first, second)) + extra
        image_diff = sum(a[1] != b[1] for a, b in zip(first, second)) + extra
        print(
            f"청크 {chunk.index} 두 번 풀기: {len(first)}장 / {len(second)}장, "
            f"시각이 다른 프레임 {time_diff}장, 화면이 다른 프레임 {image_diff}장 (기준 0장)"
        )


if __name__ == "__main__":
    import sys

    _compare_with_plain_read(sys.argv[1])
