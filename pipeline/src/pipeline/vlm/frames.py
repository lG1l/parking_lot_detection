"""후보 클립마다 VLM에 넣을 프레임을 밀도 표대로 뽑아 분석 크롭으로 자른다 (D-342, D-369). 명령의 진입점이다.

실행 (pipeline/ 폴더에서):
    uv run python -m pipeline.vlm.frames <영상> <입력 JSON> <candidates.jsonl> <출력 폴더>

이미지로 저장하는 것은 눈 확인용이다. VLM 호출 쪽(7-나)은 저장한 이미지를 읽지 않고
iter_candidate_frames를 불러 받은 프레임을 바로 요청에 넣는다 (D-342 가-6).
저장하는 프레임은 비식별화하지 않은 원본 크롭이라 local_storage/ 밖으로 내보내지 않는다 (불변 조건 3).
"""

import json
import os
import sys
from bisect import bisect_left, bisect_right
from collections.abc import Iterator
from dataclasses import dataclass, field

import cv2
import numpy as np

from pipeline.candidates.s1_base.crop import CropError
from pipeline.candidates.s1_base.inputs import AnalysisInput, Bbox, InputError, Point, load_input
from pipeline.candidates.s1_base.preview import video_size
from pipeline.candidates.s1_base.roi import RoiError, build_roi
from pipeline.candidates.s1_base.video import iter_analysis_frames, iter_analysis_times
from pipeline.vlm.frame_sheet import make_sheet

# 프레임 밀도 (06장 6.6의 밀도 표, D-369). 바꾸면 request.py 지시문의 [프레임을 뽑은 방법]도 맞춘다
DENSE_HALF_SEC = 1.0  # 유력 시점 앞뒤로 촘촘히 뽑는 길이 (초)
DENSE_STEP = 3  # 유력 시점 앞뒤: 분석 프레임 3장마다 1장 (1초에 3장쯤)
RANGE_STEP_SEC = 1.0  # 그 밖의 후보 구간: 1초에 1장
GENERAL_STEP = 20  # 일반 구간: 분석 프레임 20장마다 1장 (2초에 1장)

# 요청에 넣는 사진과 확인용 저장의 JPEG 품질 (D-372). 사진의 긴 변이 LARGE_LONG_SIDE를 넘으면 낮은 품질을 쓴다.
# 그보다 큰 사진은 가까이 찍혀 사람·차량이 크게 나오므로 품질을 낮춰도 된다고 보고 1920의 1/3로 잡았다.
# 픽셀 수는 바꾸지 않는다 (줄이지 않는다, D-342 가-4)
JPEG_QUALITY = 95
JPEG_QUALITY_LARGE = 85
LARGE_LONG_SIDE = 640

# 안내 프레임의 테두리 (BGR, D-342 가-5)
MAGENTA = (255, 0, 255)  # 파손 위치 사각형
LIME = (0, 255, 0)  # 바닥 네 모서리
_GUIDE_LINE = 2

# 시각을 소수로 다루다 생기는 오차를 흡수하는 값 (초)
_TIME_EPS = 1e-6
# 후보 목록의 시각은 소수 셋째 자리로 반올림돼 있어, 구간에 드는지 볼 때 이만큼 여유를 둔다 (초)
_ROUND_TOL = 0.002

Rect = tuple[int, int, int, int]  # x1, y1, x2, y2 (원본 픽셀)


@dataclass
class VlmFrame:
    number: int  # 클립 안에서의 순번 (1부터)
    time_sec: float  # 프레임의 실제 시각 (원본 시간, 초)
    image: np.ndarray  # 분석 크롭으로 자른 BGR 화면 (줄이지 않는다)


@dataclass
class CandidateFrames:
    number: int  # 후보 번호 (candidates.jsonl의 줄 순서, 1부터)
    start_sec: float
    end_sec: float
    guide: np.ndarray | None = None  # 안내 프레임 (영상 첫 프레임). 영상에 프레임이 없으면 None
    frames: list[VlmFrame] = field(default_factory=list)


def _runs(flags: list[bool]) -> list[tuple[int, int]]:
    """참이 이어진 조각마다 (처음, 끝) 위치를 돌려준다."""
    out = []
    start = None
    for i, flag in enumerate(flags):
        if flag and start is None:
            start = i
        if not flag and start is not None:
            out.append((start, i - 1))
            start = None
    if start is not None:
        out.append((start, len(flags) - 1))
    return out


def pick_frames(frame_times: list[float], candidate: dict) -> list[int]:
    """분석 프레임 시각 목록(시간순)에서 후보 하나에 넣을 프레임의 위치를 고른다 (06장 6.6 밀도 표).

    candidate는 후보 목록의 한 줄이다 (04장 4.8). 클립은 시작·끝 시각을 모두 포함한다.
    """
    lo = bisect_left(frame_times, candidate["start_sec"] - _TIME_EPS)
    hi = bisect_right(frame_times, candidate["end_sec"] + _TIME_EPS)
    times = frame_times[lo:hi]
    if not times:
        return []
    moments = sorted({m["at_sec"] for m in candidate["likely_moments"]})
    in_dense = [any(abs(t - m) <= DENSE_HALF_SEC + _ROUND_TOL for m in moments) for t in times]
    in_range = [
        any(a - _ROUND_TOL <= t <= b + _ROUND_TOL for a, b in candidate["motion_ranges"])
        for t in times
    ]
    # 유력 시점마다 가장 가까운 프레임
    moment_at = sorted({min(range(len(times)), key=lambda i: abs(times[i] - m)) for m in moments})
    picked = set()

    # 유력 시점 앞뒤: 조각마다 첫 유력 시점 프레임에 맞춰 DENSE_STEP장마다 1장
    for a, b in _runs(in_dense):
        anchor = next(i for i in moment_at if a <= i <= b)
        picked.update(i for i in range(a, b + 1) if (i - anchor) % DENSE_STEP == 0)
    # 그 밖의 후보 구간: 조각마다 첫 프레임부터 1초마다, 목표 시각 이상인 첫 프레임 (D-300과 같은 방식)
    for a, b in _runs([r and not d for r, d in zip(in_range, in_dense)]):
        k = 0
        for i in range(a, b + 1):
            if times[i] + _TIME_EPS >= times[a] + k * RANGE_STEP_SEC:
                picked.add(i)
                # 프레임이 빠져 목표를 건너뛰었으면 같이 넘긴다
                k = int((times[i] + _TIME_EPS - times[a]) / RANGE_STEP_SEC) + 1
    # 일반 구간(후보 구간이 아닌 곳): 조각마다 첫 프레임부터 GENERAL_STEP장마다 1장
    for a, b in _runs([not r for r in in_range]):
        picked.update(range(a, b + 1, GENERAL_STEP))
    return [lo + i for i in sorted(picked)]


def to_crop_point(point: Point, crop_rect: Rect) -> Point:
    """원본 픽셀 좌표를 크롭 안 좌표로 바꾼다."""
    return (point[0] - crop_rect[0], point[1] - crop_rect[1])


def to_crop_bbox(bbox: Bbox, crop_rect: Rect) -> Bbox:
    x1, y1 = to_crop_point((bbox[0], bbox[1]), crop_rect)
    x2, y2 = to_crop_point((bbox[2], bbox[3]), crop_rect)
    return (x1, y1, x2, y2)


def jpeg_quality(image: np.ndarray) -> int:
    """사진 한 장의 JPEG 품질. 긴 변이 LARGE_LONG_SIDE를 넘으면 낮은 품질이다 (D-372)."""
    return JPEG_QUALITY_LARGE if max(image.shape[:2]) > LARGE_LONG_SIDE else JPEG_QUALITY


def make_guide(image: np.ndarray, data: AnalysisInput, crop_rect: Rect) -> np.ndarray:
    """크롭한 프레임을 복사해 파손 위치 사각형과 바닥 네 모서리를 그린 안내 프레임을 만든다.

    복사본에 그리는 이유: 판정 프레임은 테두리가 물체를 가리지 않게 깨끗하게 둔다 (D-342 가-5).
    """
    guide = image.copy()
    x1, y1, x2, y2 = to_crop_bbox(data.damage_bbox, crop_rect)
    cv2.rectangle(guide, (x1, y1), (x2, y2), MAGENTA, _GUIDE_LINE)
    corners = np.array([to_crop_point(p, crop_rect) for p in data.floor_corners], dtype=np.int32)
    cv2.polylines(guide, [corners], True, LIME, _GUIDE_LINE)
    return guide


def load_candidates(candidates_path: str) -> list[dict]:
    """후보 목록 파일의 줄을 순서대로 읽는다 (04장 4.8)."""
    with open(candidates_path, encoding="utf-8") as f:
        return [json.loads(text) for text in f if text.strip()]


def load_clips(candidates_path: str) -> list[tuple[float, float]]:
    """후보 목록 파일에서 클립의 (시작, 끝) 시각을 줄 순서대로 읽는다 (04장 4.8)."""
    return [(line["start_sec"], line["end_sec"]) for line in load_candidates(candidates_path)]


def iter_candidate_frames(
    video_path: str, input_path: str, candidates_path: str
) -> Iterator[CandidateFrames]:
    """후보마다 안내 프레임과 판정 프레임을 후보 번호순으로 내준다.

    영상을 두 번 읽는다. 먼저 시각만 읽어 후보마다 넣을 프레임을 정하고, 다시 읽으며 그 프레임만 자른다.
    유력 시점 앞뒤를 고르려면 뒤 프레임의 시각을 미리 알아야 하는데, 클립의 프레임을 모두 쥐고 있으면
    메모리가 크기 때문이다. 한꺼번에 돌려주지 않고 후보가 끝날 때마다 내주는 것도 같은 이유다.
    안내 프레임은 영상 첫 프레임이고 모든 후보가 같은 것을 쓴다 (D-369).
    """
    width, height = video_size(video_path)
    data = load_input(input_path, width, height)
    crop_rect = build_roi(data, (width, height)).crop.rect
    x1, y1, x2, y2 = crop_rect

    candidates = load_candidates(candidates_path)
    results = [
        CandidateFrames(i + 1, line["start_sec"], line["end_sec"])
        for i, line in enumerate(candidates)
    ]
    if not results:
        return

    last_end = max(line["end_sec"] for line in candidates)
    times = []
    for time_sec in iter_analysis_times(video_path):
        if time_sec > last_end + _TIME_EPS:
            break  # 마지막 클립까지 끝났으면 영상을 더 읽지 않는다
        times.append(time_sec)
    picks = [set(pick_frames(times, line)) for line in candidates]
    last_pick = [max(pick, default=-1) for pick in picks]
    sent = 0  # 이미 내준 후보 수

    for frame in iter_analysis_frames(video_path):
        if frame.index == 0:
            guide = make_guide(frame.image[y1:y2, x1:x2], data, crop_rect)
            for result in results:
                result.guide = guide
        for pick, result in zip(picks[sent:], results[sent:]):
            if frame.index in pick:
                # 복사하지 않으면 잘라낸 조각이 원본 화면 전체를 메모리에 붙잡아 둔다
                image = frame.image[y1:y2, x1:x2].copy()
                result.frames.append(VlmFrame(len(result.frames) + 1, frame.time_sec, image))
        while sent < len(results) and frame.index >= last_pick[sent]:
            yield results[sent]
            sent += 1
        if sent == len(results):
            return
    # 화면을 풀다가 영상이 먼저 끝나면 거기까지 뽑은 것만 내준다
    yield from results[sent:]


def save_candidate(out_dir: str, candidate: CandidateFrames) -> str:
    """후보 하나의 안내 프레임과 판정 프레임을 눈 확인용 이미지로 저장하고 폴더 경로를 돌려준다."""
    folder = os.path.join(out_dir, f"c{candidate.number:02d}")
    os.makedirs(folder, exist_ok=True)
    # 안내 프레임과 판정 프레임은 같은 크롭이라 크기가 같다. 요청에 넣는 것과 같은 품질로 저장한다
    quality = [cv2.IMWRITE_JPEG_QUALITY, jpeg_quality(candidate.guide)]
    cv2.imwrite(os.path.join(folder, "guide.jpg"), candidate.guide, quality)
    for frame in candidate.frames:
        # 이름순 = 시간순이 되게 순번을 두 자리로 쓴다
        name = f"f{frame.number:02d}_t{frame.time_sec:.1f}.jpg"
        cv2.imwrite(os.path.join(folder, name), frame.image, quality)
    return folder


def save_sheet(out_dir: str, candidate: CandidateFrames) -> str:
    """후보 하나의 묶음 이미지를 저장하고 파일 경로를 돌려준다. 첫 칸은 안내 프레임이다."""
    title = (
        f"후보 {candidate.number} · {candidate.start_sec:g}~{candidate.end_sec:g}초"
        f" · {len(candidate.frames)}장"
    )
    cells = [("안내", candidate.guide)]
    for frame in candidate.frames:
        cells.append((f"[프레임 {frame.number} / t={frame.time_sec:.1f}s]", frame.image))
    path = os.path.join(out_dir, f"c{candidate.number:02d}_sheet.jpg")
    cv2.imwrite(path, make_sheet(title, cells))
    return path


def run_frames(video_path: str, input_path: str, candidates_path: str, out_dir: str) -> None:
    count = total = 0
    for candidate in iter_candidate_frames(video_path, input_path, candidates_path):
        count += 1
        label = f"후보 {candidate.number} · {candidate.start_sec:g}~{candidate.end_sec:g}초"
        if not candidate.frames:
            print(f"{label} · 프레임 없음 (영상이 클립 시작보다 먼저 끝났다)")
            continue
        folder = save_candidate(out_dir, candidate)
        save_sheet(out_dir, candidate)
        total += len(candidate.frames)
        print(f"{label} · {len(candidate.frames)}장 → {folder}")
    print(f"후보 {count}개, 판정 프레임 합계 {total}장")


if __name__ == "__main__":
    if len(sys.argv) != 5:
        print(
            "사용법: python -m pipeline.vlm.frames <영상> <입력 JSON> <candidates.jsonl> <출력 폴더>"
        )
        sys.exit(2)
    try:
        run_frames(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4])
    except (InputError, CropError, RoiError, FileNotFoundError) as e:
        print(f"오류: {e}")
        sys.exit(1)
