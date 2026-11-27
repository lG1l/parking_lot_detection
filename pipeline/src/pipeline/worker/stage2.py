"""stage2·next_batch 메시지 처리 (10-다, D-362).

stage2: 후보 탐지 + VLM 점수 → candidates → 가린 클립 → ready.
next_batch: 남은 클립 → 다음 묶음 번호 매기기 → 가린 클립 → ready (04장 4.4).

분석(run_analysis)과 결과 쓰기(write_results)를 함수 둘로 나눴다.
VLM을 부르지 않고 결과 쓰기만 따로 확인할 수 있게 하려는 것이다.

오류로 멈추면 무엇 때문에 멈췄는지 한 줄 찍고, 다시 돌리지 않는다 (개발 중 규칙, 다-8).
상태는 그대로 두고 메시지는 taken/에 남는다. 스스로 다시 돌리는 것은 16번에서 만든다.
"""

import json
import os
import shutil
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

import openai
from sqlalchemy import Engine

from pipeline.candidates.s1_base.inputs import load_input
from pipeline.candidates.s1_base.preview import video_size
from pipeline.candidates.s1_base.roi import build_roi
from pipeline.chain import (
    CANDIDATES_NAME,
    CHAIN_ERRORS,
    DIR_CANDIDATES,
    DIR_CLIPS,
    DIR_SCORES,
    READY_CLIPS,
    run_analysis_job,
    run_masking_job,
)
from pipeline.deidentify.clips import even_rect
from pipeline.vlm.call import KEY_ENV
from pipeline.vlm.score import SCORES_NAME
from pipeline.worker import db
from pipeline.worker.paths import job_dir, masked_clip_key, masked_path, raw_video_path

# 후보 묶음 하나의 후보 수 (01장 1.5 "후보 묶음"). 가짜 워커의 BATCH_SIZE와 같다
BATCH_SIZE = 10
# 처음에 준비하는 묶음 수. "처음에 준비하는 후보 클립 수"(01장 1.6)를 묶음 크기로 나눈 것이다
READY_BATCHES = READY_CLIPS // BATCH_SIZE

# 작업 폴더에 쓰는 입력 JSON의 이름 (다-2)
INPUT_NAME = "input.json"

# 후보 목록 파일에서 candidates 테이블로 가는 키 (04장 4.8). 칸 이름과 같다
CANDIDATE_KEYS = ("start_sec", "end_sec", "track_ids", "motion_ranges", "likely_moments")
# 점수 파일에서 candidates 테이블로 가는 키. reason은 DB에 넣지 않는다
SCORE_KEYS = ("vlm_score", "list_kind", "rank")


class ResultError(Exception):
    """후보 목록 파일과 점수 파일이 서로 맞지 않을 때."""


class StoppedError(Exception):
    """처리가 알려진 오류로 멈췄을 때. 어디서(where) 무엇 때문에(cause) 멈췄는지 가진다."""

    def __init__(self, where: str, cause: Exception):
        super().__init__(f"{where}에서 멈춤: {type(cause).__name__}: {cause}")


# 알려진 오류 (다-8). 이 밖의 예외는 버그라 잡지 않는다 (워커가 오류를 찍고 꺼진다)
STAGE2_ERRORS = (*CHAIN_ERRORS, openai.APIError, ResultError)


@contextmanager
def stopping_at(where: str) -> Iterator[None]:
    """이 묶음 안에서 난 알려진 오류에 "멈춘 곳"을 붙여 StoppedError로 바꾼다."""
    try:
        yield
    except STAGE2_ERRORS as e:
        raise StoppedError(where, e) from e


# ---- 파일 ↔ 값 ----
def write_input_json(out_dir: Path, vehicle: dict, damage: dict) -> Path:
    """DB의 두 payload를 1~9단계 명령이 받는 입력 JSON으로 묶어 작업 폴더에 쓴다 (다-2). 변환은 없다."""
    out_dir.mkdir(parents=True, exist_ok=True)
    input_path = out_dir / INPUT_NAME
    input_path.write_text(json.dumps({"vehicle": vehicle, "damage": damage}, ensure_ascii=False))
    return input_path


def read_jsonl(path: Path) -> list[dict]:
    """JSONL 파일의 줄 목록. 빈 줄은 건너뛴다."""
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()]


def merge_rows(candidate_lines: list[dict], score_lines: list[dict]) -> list[dict]:
    """후보 목록 파일과 점수 파일의 같은 줄을 합쳐 candidates에 넣을 값을 줄 순서대로 만든다 (다-3).

    두 파일의 줄 순서는 같다 (04장 4.8). 줄 수나 구간이 다르면 어긋난 것이라 넣지 않고 멈춘다.
    """
    if len(candidate_lines) != len(score_lines):
        raise ResultError(
            f"후보 목록은 {len(candidate_lines)}줄인데 점수 파일은 {len(score_lines)}줄입니다"
        )
    rows = []
    for number, (candidate, score) in enumerate(zip(candidate_lines, score_lines), start=1):
        if (candidate["start_sec"], candidate["end_sec"]) != (score["start_sec"], score["end_sec"]):
            raise ResultError(f"후보 {number}의 구간이 후보 목록과 점수 파일에서 다릅니다")
        row = {key: candidate[key] for key in CANDIDATE_KEYS}
        row.update({key: score[key] for key in SCORE_KEYS})
        rows.append(row)
    return rows


def clip_crop_bbox(video_path: str, input_path: str) -> list[int]:
    """가린 클립을 잘라 낸 영역 [x1, y1, x2, y2] (원본 픽셀). mask.py의 run_mask가 쓰는 계산과 같다.

    작업 안의 모든 클립이 같은 값이다 (보여줄 크롭은 클립 안에서 고정이다, D-345).
    """
    width, height = video_size(video_path)
    data = load_input(input_path, width, height)
    return list(even_rect(build_roi(data, (width, height)).display.rect))


def candidate_number(candidate_ids: list[int], candidate_id: int) -> int:
    """후보 번호(1부터). 그 작업의 후보 id를 오름차순으로 센 순서다 (다-3)."""
    return candidate_ids.index(candidate_id) + 1


def clip_source_path(out_dir: Path, number: int) -> Path:
    """비식별화 작업이 작업 폴더에 쓴 가린 클립. 파일 이름은 mask.py가 정한다."""
    return out_dir / DIR_CLIPS / f"c{number:02d}.mp4"


# ---- 처리 ----
def run_analysis(
    storage: Path, job_id: int, job, vehicle: dict, damage: dict, weights_path: str
) -> None:
    """입력 JSON을 쓰고 후보 탐지 + VLM 점수를 돈다. 작업 폴더에 후보 목록·점수 파일이 생긴다."""
    out_dir = job_dir(storage, job_id)
    with stopping_at("분석"):
        input_path = write_input_json(out_dir, vehicle, damage)
        run_analysis_job(
            str(raw_video_path(storage, job.s3_key)), str(input_path), weights_path, str(out_dir)
        )


def make_clips(engine: Engine, storage: Path, job_id: int, job, model_dir: str) -> int:
    """그 작업의 pending 클립을 모아 비식별화 작업 한 번으로 만든다 (다-5). 만든 수를 준다.

    먼저 모두 running으로 바꾸고, 가린 클립을 masked/에 복사한 뒤에 하나씩 done과 키를 쓴다.
    파일이 먼저여야 done일 때 화면이 받을 파일이 있다.
    """
    clips = db.take_pending_clips(engine, job_id)
    if not clips:
        return 0
    out_dir = job_dir(storage, job_id)
    ids = db.candidate_ids(engine, job_id)
    numbers = {clip.id: candidate_number(ids, clip.candidate_id) for clip in clips}
    with stopping_at("클립"):
        run_masking_job(
            str(raw_video_path(storage, job.s3_key)),
            str(out_dir / INPUT_NAME),
            model_dir,
            str(out_dir),
            sorted(set(numbers.values())),
        )
        for clip in clips:
            key = masked_clip_key(job.video_id, clip.id)
            target = masked_path(storage, key)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(clip_source_path(out_dir, numbers[clip.id]), target)
            db.finish_clip(engine, clip.id, key)
    return len(clips)


def write_results(engine: Engine, storage: Path, job_id: int, job, model_dir: str) -> None:
    """작업 폴더의 후보 목록·점수 파일을 DB에 넣고, 클립을 만들고, 끝 상태로 바꾼다."""
    out_dir = job_dir(storage, job_id)
    with stopping_at("결과 쓰기"):
        rows = merge_rows(
            read_jsonl(out_dir / DIR_CANDIDATES / CANDIDATES_NAME),
            read_jsonl(out_dir / DIR_SCORES / SCORES_NAME),
        )
        if not rows:
            # 후보 0건은 클립을 만들 것이 없어 ready를 거치지 않는다 (전이 14, 다-6)
            db.finish_stage2_exhausted(engine, job_id)
            print(f"job {job_id}: stage2 → exhausted (후보 0)", flush=True)
            return
        crop_bbox = clip_crop_bbox(
            str(raw_video_path(storage, job.s3_key)), str(out_dir / INPUT_NAME)
        )
        db.insert_candidates(engine, job_id, rows, crop_bbox, READY_BATCHES, BATCH_SIZE)
    clip_count = make_clips(engine, storage, job_id, job, model_dir)
    db.finish_stage2_ready(engine, job_id)
    failed = sum(row["list_kind"] == "parse_failed" for row in rows)
    print(
        f"job {job_id}: stage2 → ready (후보 {len(rows)}: main {len(rows) - failed}, "
        f"parse_failed {failed}, 클립 {clip_count})",
        flush=True,
    )


def handle_stage2(
    engine: Engine, storage: Path, job_id: int, weights_path: str, model_dir: str
) -> bool:
    """stage2 메시지 하나를 처리한다. True면 메시지를 지우고, False면 taken/에 남긴다."""
    job = db.read_job(engine, job_id)
    if job is None:
        return True
    if job.status == "stage2_running":
        # 앞서 멈춘 작업이다. 후보 탐지·VLM·클립을 다시 하지 않는다 (다-8)
        print(
            f"job {job_id}: stage2: 앞서 멈춘 작업이다 (stage2_running). 다시 돌리지 않는다",
            flush=True,
        )
        return False
    if job.status != "stage1_done" or job.input_completed_at is None:
        return True  # 맡는 상태가 아니거나 입력 전이다
    if not os.environ.get(KEY_ENV):
        # 후보 탐지를 다 돈 뒤에야 멈추는 것을 막는다 (다-9). 상태를 바꾸기 전이라 stage1_done 그대로다
        print(f"job {job_id}: stage2: {KEY_ENV}가 없어 시작하지 않는다", flush=True)
        return False
    if not db.start_stage2(engine, job_id):
        return True  # 다른 쪽이 먼저 바꿨다

    print(f"job {job_id}: 2단계 시작", flush=True)
    try:
        vehicle, damage = db.read_inputs(engine, job_id)
        run_analysis(storage, job_id, job, vehicle, damage, weights_path)
        write_results(engine, storage, job_id, job, model_dir)
    except StoppedError as e:
        print(f"오류: job {job_id}: stage2: {e}", flush=True)
        return False
    return True


def run_next_batch(engine: Engine, storage: Path, job_id: int, job, model_dir: str) -> None:
    """04장 4.4의 순서대로 다음 묶음을 준비한다: 남은 클립 → 번호 매기기 → 클립 → 전이 11."""
    made = make_clips(engine, storage, job_id, job, model_dir)  # 미리 만들던 pending 클립부터
    with stopping_at("결과 쓰기"):
        out_dir = job_dir(storage, job_id)
        crop_bbox = clip_crop_bbox(
            str(raw_video_path(storage, job.s3_key)), str(out_dir / INPUT_NAME)
        )
    if db.number_ahead(engine, job_id, BATCH_SIZE, crop_bbox):
        made += make_clips(engine, storage, job_id, job, model_dir)
    moved = db.finish_batch(engine, job_id)
    print(
        f"job {job_id}: next_batch: 클립 {made}개" + (" → ready" if moved else ""),
        flush=True,
    )


def handle_next_batch(engine: Engine, storage: Path, job_id: int, model_dir: str) -> bool:
    """next_batch 메시지 하나를 처리한다. True면 메시지를 지우고, False면 taken/에 남긴다."""
    job = db.read_job(engine, job_id)
    if job is None or job.status not in ("ready", "batch_running"):
        return True
    running = db.count_running_clips(engine, job_id)
    if running:
        # 앞선 처리가 만들다 멈춘 클립이다. 다시 만들지 않는다 (다-8)
        print(
            f"job {job_id}: running 클립 {running}개가 남아 있다 (다시 만들지 않는다)", flush=True
        )
    try:
        run_next_batch(engine, storage, job_id, job, model_dir)
    except StoppedError as e:
        print(f"오류: job {job_id}: next_batch: {e}", flush=True)
        return False
    return True
