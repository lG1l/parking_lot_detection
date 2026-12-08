"""stage2·next_batch 메시지 처리 (10-다, D-362).

stage2: 후보 탐지 + VLM 점수 → candidates → 묶음 1의 가린 클립 → ready → 이어서 묶음 2 (D-439).
next_batch: 남은 클립 → 다음 묶음 번호 매기기 → 가린 클립 → ready (04장 4.4).

분석(run_analysis)과 결과 쓰기(write_results)를 함수 둘로 나눴다.
VLM을 부르지 않고 결과 쓰기만 따로 확인할 수 있게 하려는 것이다.

오류로 멈추면 무엇 때문에 멈췄는지 한 줄 찍고, 다시 돌리지 않는다 (개발 중 규칙, 다-8).
상태는 그대로 두고 메시지는 taken/에 남는다.

"이어서 하기"를 켠 모드(AWS 모드, D-363 라-7)에서는 다시 받은 작업을 저장한 곳부터 잇는다.
작업 폴더에 무엇이 남았는지는 보지 않고 분석 결과 버킷과 DB만 본다:
후보 행이 DB에 있으면 클립 만들기부터, 없으면 버킷의 후보 목록·VLM 답을 가져와 남은 것만 한다.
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
    DIR_TRACKS,
    TRACKS_NAME,
    Models,
    run_analysis_job,
    run_masking_job,
    run_score_job,
)
from pipeline.deidentify.clips import even_rect
from pipeline.timing import record
from pipeline.vlm.call import KEY_ENV
from pipeline.vlm.score import ANSWERS_NAME, SCORES_NAME
from pipeline.worker import db, s3_store
from pipeline.worker.paths import job_dir, masked_clip_key, masked_path, raw_video_path
from pipeline.worker.s3_store import LOCAL_MODE, Mode

# 후보 묶음 하나의 후보 수 (01장 1.5 "후보 묶음"). 가짜 워커의 BATCH_SIZE와 같다
BATCH_SIZE = 10
# ready로 바꾸기 전에 클립을 만드는 묶음 수. "처음에 준비하는 후보 클립 수"(01장 1.6)가 묶음 하나다.
# 묶음 2는 ready 뒤에 이어서 만든다 (D-439)
READY_BATCHES = 1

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
        # AWS 모드의 고리가 원인의 종류로 다시 돌릴지 failed로 바꿀지 정한다 (라-6)
        self.cause = cause


# 알려진 오류 (다-8). 이 밖의 예외는 버그라 잡지 않는다 (워커가 오류를 찍고 꺼진다)
STAGE2_ERRORS = (*CHAIN_ERRORS, openai.APIError, ResultError, *s3_store.S3_ERRORS)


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
    storage: Path,
    job_id: int,
    job,
    vehicle: dict,
    damage: dict,
    weights_path: str,
    models: Models | None = None,
) -> None:
    """입력 JSON을 쓰고 후보 탐지 + VLM 점수를 돈다. 작업 폴더에 후보 목록·점수 파일이 생긴다."""
    out_dir = job_dir(storage, job_id)
    with record.span("stage2.analysis"), stopping_at("분석"):
        input_path = write_input_json(out_dir, vehicle, damage)
        run_analysis_job(
            str(raw_video_path(storage, job.s3_key)),
            str(input_path),
            weights_path,
            str(out_dir),
            models=models,
        )


def make_clips(
    engine: Engine,
    storage: Path,
    job_id: int,
    job,
    model_dir: str,
    mode: Mode = LOCAL_MODE,
    models: Models | None = None,
) -> int:
    """그 작업의 pending 클립을 모아 비식별화 작업 한 번으로 만든다 (다-5). 만든 수를 준다.

    먼저 모두 running으로 바꾸고, 가린 클립을 masked/에 복사한 뒤에 하나씩 done과 키를 쓴다.
    파일이 먼저여야 done일 때 화면이 받을 파일이 있다. AWS 모드에서는 복사한 뒤 가린 결과 버킷에도
    올리고 그 뒤에 done을 쓴다 (라-8).
    """
    clips = db.take_pending_clips(engine, job_id)
    if not clips:
        return 0
    out_dir = job_dir(storage, job_id)
    ids = db.candidate_ids(engine, job_id)
    numbers = {clip.id: candidate_number(ids, clip.candidate_id) for clip in clips}
    with record.span("stage2.clips", n=len(clips)), stopping_at("클립"):
        run_masking_job(
            str(raw_video_path(storage, job.s3_key)),
            str(out_dir / INPUT_NAME),
            model_dir,
            str(out_dir),
            sorted(set(numbers.values())),
            models,
        )
        for clip in clips:
            key = masked_clip_key(job.video_id, clip.id)
            target = masked_path(storage, key)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(clip_source_path(out_dir, numbers[clip.id]), target)
            with record.span("deid.upload", clip=numbers[clip.id]):
                s3_store.upload_masked(mode.store, storage, key)
            db.finish_clip(engine, clip.id, key)
    return len(clips)


def write_results(
    engine: Engine,
    storage: Path,
    job_id: int,
    job,
    model_dir: str,
    mode: Mode = LOCAL_MODE,
    models: Models | None = None,
) -> None:
    """작업 폴더의 후보 목록·점수 파일을 DB에 넣고, 묶음 1의 클립을 만들고, 끝 상태로 바꾼다.

    ready로 바꾼 뒤에는 멈추지 않고 다음 묶음(묶음 2)을 준비한다 (D-439).
    """
    out_dir = job_dir(storage, job_id)
    with record.span("stage2.db"), stopping_at("결과 쓰기"):
        rows = merge_rows(
            read_jsonl(out_dir / DIR_CANDIDATES / CANDIDATES_NAME),
            read_jsonl(out_dir / DIR_SCORES / SCORES_NAME),
        )
        record.info("candidates", len(rows))
        if not rows:
            # 후보 0건은 클립을 만들 것이 없어 ready를 거치지 않는다 (전이 14, 다-6)
            db.finish_stage2_exhausted(engine, job_id)
            print(f"job {job_id}: stage2 → exhausted (후보 0)", flush=True)
            return
        crop_bbox = clip_crop_bbox(
            str(raw_video_path(storage, job.s3_key)), str(out_dir / INPUT_NAME)
        )
        db.insert_candidates(engine, job_id, rows, crop_bbox, READY_BATCHES, BATCH_SIZE)
    clip_count = make_clips(engine, storage, job_id, job, model_dir, mode, models)
    db.finish_stage2_ready(engine, job_id)
    record.mark("stage2.ready")
    failed = sum(row["list_kind"] == "parse_failed" for row in rows)
    print(
        f"job {job_id}: stage2 → ready (후보 {len(rows)}: main {len(rows) - failed}, "
        f"parse_failed {failed}, 클립 {clip_count})",
        flush=True,
    )
    # 사용자가 묶음 1을 보는 동안 묶음 2를 가린다. 순서는 next_batch를 받았을 때와 같다
    run_next_batch(engine, storage, job_id, job, model_dir, mode, models)


# ---- 이어서 하기 (D-363 라-7·라-9·라-12·라-13) ----
def prepare_job(storage: Path, job_id: int, job, vehicle: dict, damage: dict, mode: Mode) -> None:
    """순서 1: 원본을 준비하고 input.json을 DB의 값으로 다시 쓴다. 작업 폴더가 비어 있어도 된다."""
    with record.span("stage2.prepare"), stopping_at("준비"):
        s3_store.prepare_raw(mode.store, storage, job.s3_key)
        write_input_json(job_dir(storage, job_id), vehicle, damage)


def require_tracks(storage: Path, job_id: int, job, mode: Mode) -> None:
    """클립을 만들 때 읽는 트랙 결과 파일을 버킷에서 가져온다 (사람 전체 가리기에 쓴다).

    버킷에 없으면 작업 폴더의 것을 쓰고, 거기에도 없으면 알려진 오류로 멈춘다.
    """
    path = job_dir(storage, job_id) / DIR_TRACKS / TRACKS_NAME
    fetched = s3_store.fetch_resume_file(mode.store, s3_store.tracks_key(job.video_id), path)
    if not fetched and not path.is_file():
        raise FileNotFoundError(f"트랙 결과 파일이 버킷에도 작업 폴더에도 없습니다: {path}")


def require_candidates(storage: Path, job_id: int, job, mode: Mode) -> None:
    """클립을 만들 때 읽는 후보 목록과 트랙 결과 파일을 버킷에서 가져온다 (라-13).

    버킷에 없으면 작업 폴더의 것을 쓰고, 거기에도 없으면 알려진 오류로 멈춘다.
    """
    path = job_dir(storage, job_id) / DIR_CANDIDATES / CANDIDATES_NAME
    with stopping_at("후보 목록 가져오기"):
        fetched = s3_store.fetch_resume_file(
            mode.store, s3_store.candidates_key(job.video_id), path
        )
        if not fetched and not path.is_file():
            raise FileNotFoundError(f"후보 목록이 버킷에도 작업 폴더에도 없습니다: {path}")
        require_tracks(storage, job_id, job, mode)


def resume_analysis(
    storage: Path, job_id: int, job, weights_path: str, mode: Mode, models: Models | None = None
) -> None:
    """순서 2~3: 버킷에 후보 목록이 있으면 탐지를 건너뛰고, 답이 있는 후보는 VLM을 부르지 않는다.

    후보 목록이 없으면 탐지 도중에 후보가 확정되는 대로 VLM을 부른다 (D-436).
    후보 목록과 트랙 결과 파일은 만들자마자, VLM 답은 하나 적을 때마다 분석 결과 버킷에 올린다 (라-9).
    """
    out_dir = job_dir(storage, job_id)
    video_path = str(raw_video_path(storage, job.s3_key))
    input_path = str(out_dir / INPUT_NAME)
    candidates_path = out_dir / DIR_CANDIDATES / CANDIDATES_NAME
    answers_path = out_dir / DIR_SCORES / ANSWERS_NAME
    candidates_key = s3_store.candidates_key(job.video_id)
    answers_key = s3_store.answers_key(job.video_id)

    def upload_answers(path: str) -> None:
        s3_store.upload_resume_file(mode.store, Path(path), answers_key)

    def upload_detected() -> None:
        # 트랙 결과를 먼저 올린다. 후보 목록이 버킷에 있으면 트랙 결과도 있어야 탐지를 건너뛸 수 있다
        s3_store.upload_resume_file(
            mode.store, out_dir / DIR_TRACKS / TRACKS_NAME, s3_store.tracks_key(job.video_id)
        )
        s3_store.upload_resume_file(mode.store, candidates_path, candidates_key)

    with record.span("stage2.analysis"), stopping_at("분석"):
        # 답 파일은 탐지보다 먼저 가져온다. 탐지 도중에 확정된 후보가 저장된 답을 쓴다 (D-436 결정 6)
        if not s3_store.fetch_resume_file(mode.store, answers_key, answers_path):
            # 버킷에 있는 것이 기준이다. 올리지 못한 채 작업 폴더에만 남은 답은 쓰지 않는다
            answers_path.unlink(missing_ok=True)
        if s3_store.fetch_resume_file(mode.store, candidates_key, candidates_path):
            print(f"job {job_id}: 후보 목록을 버킷에서 가져왔다 (탐지를 건너뛴다)", flush=True)
            require_tracks(storage, job_id, job, mode)
            run_score_job(video_path, input_path, str(out_dir), upload_answers, use_saved=True)
        else:
            # 트랙 결과와 후보 목록은 VLM 오류가 올라오기 전에 올라간다 (D-436 결정 5)
            run_analysis_job(
                video_path,
                input_path,
                weights_path,
                str(out_dir),
                upload_answers,
                use_saved=True,
                on_detected=upload_detected,
                models=models,
            )


def resume_clips(
    engine: Engine,
    storage: Path,
    job_id: int,
    job,
    model_dir: str,
    mode: Mode,
    models: Models | None = None,
) -> None:
    """후보 행이 이미 DB에 있을 때: 분석을 다시 하지 않고 클립 만들기부터 한다 ("다시 받았을 때" 3행)."""
    require_candidates(storage, job_id, job, mode)
    db.reset_running_clips(engine, job_id)
    clip_count = make_clips(engine, storage, job_id, job, model_dir, mode, models)
    db.finish_stage2_ready(engine, job_id)
    record.mark("stage2.ready")
    print(f"job {job_id}: stage2 → ready (클립부터 이었다, 클립 {clip_count})", flush=True)
    run_next_batch(engine, storage, job_id, job, model_dir, mode, models)


def resume_stage2(
    engine: Engine,
    storage: Path,
    job_id: int,
    job,
    weights_path: str,
    model_dir: str,
    mode: Mode,
    models: Models | None = None,
) -> None:
    """ "2단계를 이어서 하는 순서"대로 저장한 곳부터 잇는다."""
    vehicle, damage = db.read_inputs(engine, job_id)
    prepare_job(storage, job_id, job, vehicle, damage, mode)
    if db.candidate_ids(engine, job_id):
        resume_clips(engine, storage, job_id, job, model_dir, mode, models)
        return
    resume_analysis(storage, job_id, job, weights_path, mode, models)
    write_results(engine, storage, job_id, job, model_dir, mode, models)


def handle_stage2(
    engine: Engine,
    storage: Path,
    job_id: int,
    weights_path: str,
    model_dir: str,
    mode: Mode = LOCAL_MODE,
    models: Models | None = None,
) -> bool:
    """stage2 메시지 하나를 처리한다. True면 메시지를 지우고, False면 남긴다."""
    job = db.read_job(engine, job_id)
    if job is None:
        return True
    if job.status == "stage2_running":
        if not mode.resume:
            # 앞서 멈춘 작업이다. 후보 탐지·VLM·클립을 다시 하지 않는다 (다-8)
            print(
                f"job {job_id}: stage2: 앞서 멈춘 작업이다 (stage2_running). 다시 돌리지 않는다",
                flush=True,
            )
            return False
        # 이어서 하기를 켰으면 저장한 곳부터 잇는다 (라-7)
    elif mode.resume and job.status in ("ready", "batch_running"):
        # ready 뒤에 묶음 2를 준비하다 죽어 다시 받은 것이다. next_batch를 받았을 때와 같은 길로 잇는다 (D-439)
        return handle_next_batch(engine, storage, job_id, model_dir, mode, models)
    elif job.status != "stage1_done" or job.input_completed_at is None:
        return True  # 맡는 상태가 아니거나 입력 전이다
    else:
        if not os.environ.get(KEY_ENV):
            # 후보 탐지를 다 돈 뒤에야 멈추는 것을 막는다 (다-9). 상태를 바꾸기 전이라 stage1_done 그대로다
            print(f"job {job_id}: stage2: {KEY_ENV}가 없어 시작하지 않는다", flush=True)
            return False
        if not db.start_stage2(engine, job_id):
            return True  # 다른 쪽이 먼저 바꿨다

    print(f"job {job_id}: 2단계 시작", flush=True)
    try:
        with record.span("stage2"):
            if mode.resume:
                resume_stage2(engine, storage, job_id, job, weights_path, model_dir, mode, models)
            else:
                vehicle, damage = db.read_inputs(engine, job_id)
                run_analysis(storage, job_id, job, vehicle, damage, weights_path, models)
                write_results(engine, storage, job_id, job, model_dir, models=models)
    except StoppedError as e:
        if mode.resume:
            raise  # AWS 모드에서는 고리가 오류 종류를 갈라 다시 돌리거나 failed로 바꾼다 (라-6)
        print(f"오류: job {job_id}: stage2: {e}", flush=True)
        return False
    return True


def run_next_batch(
    engine: Engine,
    storage: Path,
    job_id: int,
    job,
    model_dir: str,
    mode: Mode = LOCAL_MODE,
    models: Models | None = None,
) -> None:
    """04장 4.4의 순서대로 다음 묶음을 준비한다: 남은 클립 → 번호 매기기 → 클립 → 전이 11."""
    # 미리 만들던 pending 클립부터
    made = make_clips(engine, storage, job_id, job, model_dir, mode, models)
    with stopping_at("결과 쓰기"):
        out_dir = job_dir(storage, job_id)
        crop_bbox = clip_crop_bbox(
            str(raw_video_path(storage, job.s3_key)), str(out_dir / INPUT_NAME)
        )
    if db.number_ahead(engine, job_id, BATCH_SIZE, crop_bbox):
        made += make_clips(engine, storage, job_id, job, model_dir, mode, models)
    moved = db.finish_batch(engine, job_id)
    print(
        f"job {job_id}: next_batch: 클립 {made}개" + (" → ready" if moved else ""),
        flush=True,
    )


def handle_next_batch(
    engine: Engine,
    storage: Path,
    job_id: int,
    model_dir: str,
    mode: Mode = LOCAL_MODE,
    models: Models | None = None,
) -> bool:
    """next_batch 메시지 하나를 처리한다. True면 메시지를 지우고, False면 남긴다."""
    job = db.read_job(engine, job_id)
    if job is None or job.status not in ("ready", "batch_running"):
        return True
    try:
        if mode.resume:
            # 작업 폴더가 비어 있어도 돌게 원본·input.json·후보 목록을 다시 마련한다 (라-13).
            # 앞선 처리가 running으로 남긴 클립은 되돌려 다시 만든다 (라-7)
            vehicle, damage = db.read_inputs(engine, job_id)
            prepare_job(storage, job_id, job, vehicle, damage, mode)
            require_candidates(storage, job_id, job, mode)
            db.reset_running_clips(engine, job_id)
        else:
            running = db.count_running_clips(engine, job_id)
            if running:
                # 앞선 처리가 만들다 멈춘 클립이다. 다시 만들지 않는다 (다-8)
                print(
                    f"job {job_id}: running 클립 {running}개가 남아 있다 (다시 만들지 않는다)",
                    flush=True,
                )
        run_next_batch(engine, storage, job_id, job, model_dir, mode, models)
    except StoppedError as e:
        if mode.resume:
            raise  # stage2와 같다
        print(f"오류: job {job_id}: next_batch: {e}", flush=True)
        return False
    return True
