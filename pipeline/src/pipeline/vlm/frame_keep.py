"""탐지가 푼 프레임에서 VLM용 프레임을 꺼낸다 (06장 6.6 "프레임을 꺼내는 곳", D-435).

디코더가 분석 크롭 사각형으로 자른 조각을 줄이기 전에 한 벌(원본 크롭) 남겨 메모리에 쥐고,
후보가 확정되면 거기서 꺼낸다. 영상을 VLM용으로 한 번 더 풀지 않으려는 것이다.
원본 크롭은 비식별화하지 않은 화면이라 파일로 쓰지 않는다 (불변 조건 3).
"""

import hashlib
import json
import os
import threading
from collections.abc import Callable
from dataclasses import dataclass

import numpy as np

from pipeline.candidates.s1_base.chunks import (
    CHUNK_SEC,
    DECODER_COUNT,
    Chunk,
    decode_chunk,
    split_chunks,
    video_duration_sec,
)
from pipeline.candidates.s1_base.crop import Crop
from pipeline.candidates.s1_base.inputs import AnalysisInput, load_input
from pipeline.candidates.s1_base.preview import video_size
from pipeline.candidates.s1_base.roi import build_roi
from pipeline.candidates.s1_base.video import SAMPLING_FPS
from pipeline.candidates.s3_tracks.track_preview import make_track_preview
from pipeline.candidates.s5_clips.candidate_list import CANDIDATES_FILE
from pipeline.candidates.s5_clips.flow_candidates import new_flow_judge, write_results
from pipeline.vlm.call import CallError
from pipeline.vlm.frames import (
    CandidateFrames,
    Rect,
    VlmFrame,
    iter_candidate_frames,
    load_candidates,
    make_guide,
    pick_frames,
)

# "VLM 프레임 보관 상한": 쥔 원본 크롭의 바이트 합이 이 값을 넘으면 오래된 것부터 버린다 (01장 1.6)
KEEP_LIMIT_BYTES = 4 * 1024**3
# "청크 대기 상한": 디코더가 풀어 두고 차례를 기다리는 원본 크롭의 바이트 합 (01장 1.6)
CHUNK_WAIT_LIMIT_BYTES = 4 * 1024**3

# 꺼낸 경로 (frames_check.jsonl의 path)
PATH_HELD = "held"  # 쥐고 있던 것에서 꺼냈다
PATH_REDECODE = "redecode"  # 쥐고 있지 않은 프레임이 있어 걸친 청크를 다시 풀어 꺼냈다

CHECK_FILE = "frames_check.jsonl"
_BGR_BYTES = 3  # 픽셀 하나의 바이트 수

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


def chunk_crop_bytes(crop: Crop) -> int:
    """청크 하나에 든 분석 프레임의 원본 크롭을 모두 합친 크기."""
    return crop.width * crop.height * _BGR_BYTES * round(CHUNK_SEC * SAMPLING_FPS)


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

    def __init__(
        self, limit_bytes: int = KEEP_LIMIT_BYTES, decoder_count: int = DECODER_COUNT
    ) -> None:
        self._limit_bytes = limit_bytes
        # detect가 읽어 간다. 풀어 두는 청크 수 (waiting_chunk_count로 계산해 넣는다)
        self.decoder_count = decoder_count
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

    def take(self, indexes: list[int]) -> list[np.ndarray] | None:
        """고른 프레임의 원본 크롭을 돌려준다. 한 장이라도 없으면 None이다.

        있는지 묻기와 꺼내기를 한 번에 한다. 그 사이에 디코더 쪽이 상한을 넘겨 버릴 수 있기 때문이다.
        보관함에서 빼지는 않는다 (이웃 클립이 겹칠 수 있다).
        """
        with self._lock:
            if not all(index in self._images for index in indexes):
                return None
            return [self._images[index] for index in indexes]

    def _drop_oldest(self) -> None:
        index = next(iter(self._images))
        self._bytes -= self._images.pop(index).nbytes


def redecode_crops(
    video_path: str, crop_rect: Rect, start_sec: float, end_sec: float, times: list[float]
) -> list[np.ndarray]:
    """클립에 걸친 청크를 다시 풀어, times의 시각에 해당하는 프레임의 원본 크롭을 그 순서대로 돌려준다.

    청크 경계와 프레임 고르기는 탐지와 같은 것(split_chunks, decode_chunk)을 써서 시각이 정확히 같다.
    같은 시각의 프레임이 없으면 다른 프레임으로 대신하지 않고 오류를 낸다.
    """
    x1, y1, x2, y2 = crop_rect
    wanted = set(times)
    found: dict[float, np.ndarray] = {}
    chunks = split_chunks(video_duration_sec(video_path))
    for chunk in chunks_over(chunks, start_sec, end_sec):
        for time_sec, image in decode_chunk(video_path, chunk):
            if time_sec in wanted:
                # 복사하지 않으면 잘라낸 조각이 원본 화면 전체를 메모리에 붙잡아 둔다
                found[time_sec] = image[y1:y2, x1:x2].copy()
    missing = [t for t in times if t not in found]
    if missing:
        raise RuntimeError(f"다시 푼 청크에 없는 프레임 시각이 있습니다: {missing}")
    return [found[t] for t in times]


@dataclass
class PendingFrames:
    """확정된 후보 하나와, 그 후보의 프레임을 만드는 함수 (D-436).

    쥔 프레임은 이미 잡아 두었다. 다시 풀기는 make를 부를 때 한다. 추적 스레드가 아니라
    VLM 스레드에서 부르게 하려는 것이다.
    """

    number: int
    start_sec: float
    end_sec: float
    frame_count: int
    path: str  # PATH_HELD 또는 PATH_REDECODE
    make: Callable[[], CandidateFrames]


class FrameTaker:
    """후보가 확정될 때마다 그 후보의 프레임을 만드는 함수를 on_pending에 넘긴다.

    FlowJudge의 clip_watcher로 쓴다. 고르는 규칙은 영상을 따로 푸는 길(iter_candidate_frames)과 같은
    pick_frames다. 고른 프레임을 모두 쥐고 있으면 거기서 꺼내고, 한 장이라도 없으면 걸친 청크를
    다시 풀어 전부 거기서 꺼낸다. 후보 하나 안에서 두 경로를 섞지 않는다.
    """

    def __init__(
        self,
        keep: FrameKeep,
        video_path: str,
        data: AnalysisInput,
        crop_rect: Rect,
        on_pending: Callable[[PendingFrames], None],
    ) -> None:
        self._keep = keep
        self._video_path = video_path
        self._data = data
        self._crop_rect = crop_rect
        self._on_pending = on_pending
        self._guide: np.ndarray | None = None
        self._count = 0  # 지금까지 확정된 후보 수

    def on_keep_from(self, time_sec: float) -> None:
        self._keep.drop_before(time_sec)

    def on_candidate(self, line: dict) -> None:
        self._count += 1
        number, start_sec, end_sec = self._count, line["start_sec"], line["end_sec"]
        times = self._keep.times()
        picks = pick_frames(times, line)
        if not picks:
            # 고르기는 시각만으로 하므로 여기서 안다. 탐지를 멈춘다 (D-436 결정 7)
            raise CallError(f"후보 {number}의 프레임이 없다 (영상이 클립 시작보다 먼저 끝났다)")
        pick_times = [times[i] for i in picks]
        # 하한을 알리기 전에 잡아야 버려지지 않는다. 없으면 make를 부를 때 다시 푼다
        held = self._keep.take(picks)
        if self._guide is None and self._keep.first is not None:
            # 안내 프레임은 영상 첫 프레임이고 모든 후보가 같은 것을 쓴다 (D-373)
            self._guide = make_guide(self._keep.first, self._data, self._crop_rect)
        guide = self._guide

        def make() -> CandidateFrames:
            images = held
            if images is None:
                images = redecode_crops(
                    self._video_path, self._crop_rect, start_sec, end_sec, pick_times
                )
            frames = [
                VlmFrame(n, time_sec, image)
                for n, (time_sec, image) in enumerate(zip(pick_times, images), 1)
            ]
            return CandidateFrames(number, start_sec, end_sec, guide, frames)

        path = PATH_REDECODE if held is None else PATH_HELD
        self._on_pending(PendingFrames(number, start_sec, end_sec, len(picks), path, make))


def _digest(image: np.ndarray | None) -> str | None:
    return None if image is None else hashlib.sha1(image.tobytes()).hexdigest()


def frames_digest(frames: CandidateFrames) -> dict:
    """후보 하나의 프레임을 견줄 값. 화면은 들고 있지 않고 해시만 남긴다 (불변 조건 3)."""
    return {
        "times": [frame.time_sec for frame in frames.frames],
        "pixels": [_digest(frame.image) for frame in frames.frames],
        "guide": _digest(frames.guide),
    }


def check_frames(
    video_path: str,
    input_path: str,
    weights_path: str,
    out_dir: str,
    limit_bytes: int = KEEP_LIMIT_BYTES,
) -> None:
    """확인 명령: 탐지 도중에 꺼낸 프레임이 영상을 따로 풀어 뽑은 프레임과 같은지 견줘 쓴다 (D-435).

    보관을 켜고 탐지를 한 번 돌린 뒤, 그 실행이 쓴 후보 목록으로 iter_candidate_frames를 돌려
    후보마다 견준다. 결과는 out_dir의 frames_check.jsonl이다. 화면은 저장하지 않는다.
    """
    # chain이 이 모듈을 쓰는 쪽(flow_score)을 불러오므로 맨 위에서 불러오면 서로 물린다
    from pipeline.chain import DIR_CANDIDATES, DIR_FILTER, DIR_TRACKS

    size = video_size(video_path)
    data = load_input(input_path, *size)
    crop = build_roi(data, size).crop
    keep = FrameKeep(limit_bytes, waiting_chunk_count(chunk_crop_bytes(crop)))
    taken: dict[tuple[float, float], tuple[str, dict]] = {}

    def on_pending(pending: PendingFrames) -> None:
        # 받자마자 만든다. 이 확인은 프레임이 같은지만 본다
        taken[(pending.start_sec, pending.end_sec)] = (pending.path, frames_digest(pending.make()))

    flow = new_flow_judge(data, size, FrameTaker(keep, video_path, data, crop.rect, on_pending))
    tracks_dir = os.path.join(out_dir, DIR_TRACKS)
    candidates_dir = os.path.join(out_dir, DIR_CANDIDATES)
    make_track_preview(
        video_path,
        input_path,
        weights_path,
        tracks_dir,
        None,
        make_video=False,
        watcher=flow,
        crop_keeper=keep,
    )
    write_results(flow, tracks_dir, os.path.join(out_dir, DIR_FILTER), candidates_dir)

    candidates_path = os.path.join(candidates_dir, CANDIDATES_FILE)
    base = {
        (frames.start_sec, frames.end_sec): frames_digest(frames)
        for frames in iter_candidate_frames(video_path, input_path, candidates_path)
    }
    lines = []
    for number, candidate in enumerate(load_candidates(candidates_path), 1):
        key = (candidate["start_sec"], candidate["end_sec"])
        path, mine = taken[key]
        lines.append(
            {
                "number": number,
                "start_sec": key[0],
                "end_sec": key[1],
                "path": path,
                "frame_count": len(mine["times"]),
                "same_times": mine["times"] == base[key]["times"],
                "same_pixels": mine["pixels"] == base[key]["pixels"],
                "same_guide": mine["guide"] == base[key]["guide"],
            }
        )
    with open(os.path.join(out_dir, CHECK_FILE), "w", encoding="utf-8") as f:
        f.writelines(json.dumps(line, ensure_ascii=False) + "\n" for line in lines)
    same = sum(line["same_times"] and line["same_pixels"] and line["same_guide"] for line in lines)
    held = sum(line["path"] == PATH_HELD for line in lines)
    print(
        f"후보 {len(lines)}개 · 쥐는 경로 {held}개 · 다시 푸는 경로 {len(lines) - held}개"
        f" · 기존 방식과 같음 {same}개"
    )
