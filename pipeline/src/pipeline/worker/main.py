"""pipeline 워커의 진입점 (10-나·10-다·10-라·10-마, D-361·D-362·D-363·D-365).

APP_MODE=local이면 폴더 큐에서, aws이면 SQS에서 메시지를 받아 처리한다 (라-1).
stage1·still_mask 메시지는 이 파일이, stage2·next_batch 메시지는 stage2.py가 처리한다.

AWS 모드는 원본을 S3에서 내려받고 가린 파일을 S3로 올리며, 오류로 멈춘 메시지를 지우지 않아
SQS가 다시 전달하게 한다. 오류 종류와 받은 횟수로 failed로 바꿀지 정한다 (라-5·라-6).
AWS 클라이언트는 이 파일의 main()에서만 만든다. 자격 증명은 boto3가 찾는 EC2 역할만 쓴다 (라-2).
AWS 모드는 할 일 없이 대기 시간이 지나면 SQS·DB를 한 번 더 보고 OS를 종료한다 (마-3, idle.py).

실행 (pipeline/ 폴더에서. APP_MODE·DATABASE_URL은 backend/.env와 같은 값이다. Ctrl+C로 끝낸다.
stage2는 VLM을 부르므로 --env-file로 .env의 OPENAI_API_KEY를 넣어 준다):
    uv run --env-file .env python -m pipeline.worker.main <YOLO 가중치> <비식별화 모델 폴더>

쓰는 자리와 순서는 backend의 가짜 워커(backend/local/fake_worker.py)와 같다.
이 워커와 가짜 워커는 같은 큐를 보므로 함께 켜지 않는다.
"""

import json
import os
import shutil
import subprocess
import sys
import time
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

import boto3
import cv2
import openai
from sqlalchemy import Engine
from sqlalchemy.exc import SQLAlchemyError

from pipeline.candidates.s1_base.chunks import CHUNK_SEC, DECODER_COUNT
from pipeline.candidates.s3_tracks.channel_a import YOLO_BATCH_MAX
from pipeline.candidates.s3_tracks.track_preview import _STAGE_QUEUE_SIZE
from pipeline.chain import CHAIN_ERRORS, DIR_STILL, Models, open_models, run_still_job
from pipeline.deidentify.detect import BATCH_MAX, PREPARE_THREADS
from pipeline.still import mask_review_boxes
from pipeline.timing import record
from pipeline.vlm.call import KEY_ENV
from pipeline.vlm.score import MAX_CONCURRENT_CALLS
from pipeline.worker import db, folder_queue, idle, memory, s3_store, sqs_queue, stage2
from pipeline.worker.paths import (
    aws_timing_dir,
    job_dir,
    masked_path,
    masked_review_still_key,
    masked_still_key,
    masked_video_dir,
    queue_dir,
    raw_video_path,
    storage_root,
    timing_dir,
)
from pipeline.worker.s3_store import LOCAL_MODE, S3_ERRORS, Mode, RawObjectMissing, S3Store

# 큐에 메시지가 없을 때 다시 보기까지 쉬는 시간 (초). 가짜 워커와 같다
POLL_SECONDS = 1

# 메시지를 받은 뒤 처리하기 전에 쉬는 시간 (초). backend는 상태를 바꾸는 트랜잭션 안에서 메시지를 먼저 보낸다.
# 기다리던 워커가 바로 받으면 바뀌기 전 상태를 보고 메시지를 지워, 재전송(10분)까지 작업이 멈춘다
COMMIT_WAIT_SECONDS = 1

# 정지 장면 작업이 작업 폴더의 1_still/ 아래에 쓰는 파일 이름 (still.py)
DETECTIONS_NAME = "detections.json"
MASKED_STILL_NAME = "0.jpg"

# 이 환경변수가 "1"일 때만 처리 시간 기록을 남긴다 (D-449 가). 기본은 꺼짐이다
TIMING_ENV = "TIMING_RECORD"
# 기록 파일의 머리 줄에 함께 적는 실행 조건 (D-449 바). 기록을 볼 때 어떤 설정으로 돌았는지 알려는 것이다
RUN_CONSTS = {
    "chunk_sec": CHUNK_SEC,
    "decoder_count": DECODER_COUNT,
    "yolo_batch_max": YOLO_BATCH_MAX,
    "stage_queue_size": _STAGE_QUEUE_SIZE,
    "deid_batch_max": BATCH_MAX,
    "deid_prepare_threads": PREPARE_THREADS,
    "vlm_max_concurrent_calls": MAX_CONCURRENT_CALLS,
}


class VideoInfoError(Exception):
    """영상의 폭·높이·fps·프레임 수를 읽지 못했을 때."""


# 알려진 오류. 이 밖의 예외는 버그라 잡지 않는다 (나-7). S3 오류는 AWS 모드에서만 난다
WORKER_ERRORS = (*CHAIN_ERRORS, VideoInfoError, *S3_ERRORS)

# AWS 모드에 있어야 하는 환경변수 이름 (라-1). backend와 같은 이름이다
AWS_ENV_NAMES = (
    "DATABASE_URL",
    "AWS_REGION",
    "S3_BUCKET_PREFIX",
    "SQS_QUEUE_URL",
    "LOCAL_STORAGE_DIR",
    KEY_ENV,
    idle.ENV_NAME,
)

# 메시지 종류마다 워커가 맡은 상태들 (04장 4.4). failed로 바꿀 때 이 상태일 때만 바꾼다.
# stage2는 ready 뒤에 묶음 2도 가리므로, 그사이 [다음]이 눌린 batch_running도 맡는다 (D-439).
# ready는 맡은 상태가 아니다. 묶음 1은 볼 수 있어야 해서 failed로 바꾸지 않는다
HELD_STATUS = {
    "stage1": ("stills_running",),
    "still_mask": ("still_masking",),
    "stage2": ("stage2_running", "batch_running"),
    "next_batch": ("batch_running",),
}

# 죽은 작업 이어서 하기 상한 (01장 1.6, D-94). 처음 돌린 것까지 이만큼 돌리고, 그다음에 받으면 failed다
RESUME_LIMIT = 3

# analysis_jobs.failure_kind에 적는 값 (04장 4.4 전이 13, D-112)
FAILURE_INPUT = "input_error"
FAILURE_VLM = "vlm_outage"
FAILURE_DIED = "worker_died"

# 다시 해도 같은 오류 (라-6). 원본이 없거나 영상을 못 읽는 것, API의 인증 실패(401)·요청 거절(400)이다
INPUT_ERRORS = (RawObjectMissing, VideoInfoError)


def failure_kind_for(error: Exception, receive_count: int) -> str | None:
    """알려진 오류와 받은 횟수로 failed의 종류를 정한다. None이면 다시 돌린다 (라-6, AWS 모드).

    입력 오류와 VLM API 오류는 받은 횟수와 상관없이 바로 failed다. VLM API 오류는 호출 자리에서
    이미 다시 보낸 뒤에 올라온 것이라, 분석 전체를 다시 돌리지 않는다 (D-454).
    그 밖은 마지막 차례(받은 횟수가 상한)에 났을 때만 failed다.
    """
    if isinstance(error, INPUT_ERRORS):
        return FAILURE_INPUT
    if isinstance(error, openai.APIError):
        return FAILURE_VLM
    if receive_count < RESUME_LIMIT:
        return None
    return FAILURE_DIED


# ---- 처리 시간 기록 (D-449) ----
@dataclass(frozen=True)
class Timing:
    """처리 시간 기록을 켰을 때 고리가 들고 다니는 값. 워커가 시작할 때 한 번 정한다."""

    folder: Path  # 기록 파일을 두는 폴더
    commit: str  # 워커가 돌리는 코드의 커밋 해시. 못 읽었으면 빈 값이다


def read_commit() -> str:
    """지금 코드의 커밋 해시(짧게). 커밋하지 않은 변경이 있으면 끝에 +를 붙인다. 못 읽으면 빈 값이다."""
    folder = Path(__file__).parent
    try:
        commit = subprocess.run(
            ["git", "rev-parse", "--short", "HEAD"],
            cwd=folder,
            capture_output=True,
            text=True,
            check=True,
            timeout=10,
        ).stdout.strip()
        changed = subprocess.run(
            ["git", "status", "--porcelain", "--untracked-files=no"],
            cwd=folder,
            capture_output=True,
            text=True,
            check=True,
            timeout=10,
        ).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        # git이 없거나 저장소가 아닌 곳이다. 기록에 해시만 비고 워커는 그대로 돈다
        return ""
    return commit + ("+" if changed else "")


def read_timing(folder: Path) -> Timing | None:
    """설정이 켜져 있으면 기록에 쓸 값을 주고, 아니면 None을 준다. 어느 쪽인지 한 줄 찍는다."""
    if os.environ.get(TIMING_ENV) != "1":
        print("처리 시간 기록: 끔", flush=True)
        return None
    print(f"처리 시간 기록: 켬 ({folder})", flush=True)
    return Timing(folder, read_commit())


def timed_message(
    timing: Timing | None,
    job_id: int,
    kind: str,
    sent_sec: float | None,
    handle: Callable[[], bool],
) -> bool:
    """메시지 하나의 처리(handle)를 기록을 연 채로 돈다. 설정이 꺼져 있으면 그냥 돈다.

    두 모드의 고리가 모두 여기를 지난다. 처리가 예외로 끝나도 그때까지의 기록은 파일에 남는다.
    """
    if timing is None:
        return handle()
    record.open_record(timing.folder, job_id, kind, timing.commit, RUN_CONSTS)
    try:
        record.mark("msg.received")
        if sent_sec is not None:
            # SQS가 메시지를 받아 둔 시각. 받은 시각에서 빼면 대기열에서 기다린 시간이다
            record.info("msg.sent", sent_sec)
        with record.span("msg"):
            return handle()
    finally:
        record.close_record()


def start_sampler(folder: Path) -> subprocess.Popen | None:
    """자원 표본기를 별도 프로세스로 켠다 (D-449 마). 못 켜면 None을 주고 워커는 그대로 돈다."""
    command = [sys.executable, "-m", "pipeline.timing.sampler", str(os.getpid()), str(folder)]
    try:
        return subprocess.Popen(command)
    except OSError as e:
        print(f"자원 표본기를 켜지 못했습니다. 구간 기록만 남깁니다: {e}", flush=True)
        return None


def stop_sampler(sampler: subprocess.Popen | None) -> None:
    """표본기를 끈다. 표본기는 SIGTERM을 받으면 nvidia-smi를 끄고 나간다."""
    if sampler is None:
        return
    sampler.terminate()
    try:
        sampler.wait(timeout=5)
    except subprocess.TimeoutExpired:
        sampler.kill()


# ---- 1단계 ----
def read_video_info(video_path: str) -> dict:
    """영상의 길이(초)·fps·폭·높이를 OpenCV로 읽는다. 길이 = 프레임 수 ÷ fps (나-6)."""
    capture = cv2.VideoCapture(video_path)
    width = int(capture.get(cv2.CAP_PROP_FRAME_WIDTH))
    height = int(capture.get(cv2.CAP_PROP_FRAME_HEIGHT))
    fps = capture.get(cv2.CAP_PROP_FPS)
    frame_count = capture.get(cv2.CAP_PROP_FRAME_COUNT)
    capture.release()
    if width <= 0 or height <= 0 or fps <= 0 or frame_count <= 0:
        raise VideoInfoError(f"영상 정보를 읽지 못했습니다: {video_path}")
    return {"duration_sec": frame_count / fps, "fps": fps, "width": width, "height": height}


def run_stage1(
    engine: Engine,
    storage: Path,
    job_id: int,
    job,
    weights_path: str,
    model_dir: str,
    mode: Mode = LOCAL_MODE,
    models: Models | None = None,
) -> None:
    """정지 장면을 만들고, 가린 화면을 masked/에 둔 뒤에 DB에 결과를 쓴다 (나-5).

    파일이 먼저여야 상태가 still_review일 때 관리자 화면이 볼 파일이 있다 (D-459).
    AWS 모드에서는 먼저 원본을 내려받고, 가린 화면을 버킷에 올린 뒤에 DB를 쓴다 (라-8).
    """
    with record.span("stage1.fetch"):
        s3_store.prepare_raw(mode.store, storage, job.s3_key)
    video_path = str(raw_video_path(storage, job.s3_key))
    out_dir = job_dir(storage, job_id)
    with record.span("stage1.still"):
        run_still_job(video_path, weights_path, model_dir, str(out_dir), models)
    video_info = read_video_info(video_path)
    # 길이(초)·fps·폭·높이다. 프레임 수는 길이 × fps다
    record.info("video", video_info)
    detections = json.loads((out_dir / DIR_STILL / DETECTIONS_NAME).read_text())

    key = masked_still_key(job.video_id)
    target = masked_path(storage, key)
    with record.span("stage1.upload"):
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(out_dir / DIR_STILL / MASKED_STILL_NAME, target)
        s3_store.upload_masked(mode.store, storage, key)

    with record.span("stage1.db"):
        written = db.write_stage1_result(engine, job_id, job.video_id, video_info, key, detections)
    if written:
        print(f"job {job_id}: 1단계 끝 (차량 {len(detections)}대)", flush=True)
    else:
        print(f"job {job_id}: 상태가 stills_running이 아니라 결과를 쓰지 않았습니다", flush=True)


def handle_stage1(
    engine: Engine,
    storage: Path,
    job_id: int,
    weights_path: str,
    model_dir: str,
    mode: Mode = LOCAL_MODE,
    models: Models | None = None,
) -> bool:
    """stage1 메시지 하나를 처리한다. True면 메시지를 지우고, False면 taken/에 남긴다."""
    job = db.read_job(engine, job_id)
    if job is None:
        return True
    if job.status == "queued":
        if not db.start_stage1(engine, job_id):
            return True  # 다른 쪽이 먼저 바꿨다
    elif job.status != "stills_running":
        return True  # 이미 처리했거나 맡는 상태가 아니다
    # stills_running으로 받았으면 앞선 처리가 죽은 것이라 처음부터 다시 한다 (06장 6.2)

    print(f"job {job_id}: 1단계 시작", flush=True)
    try:
        with record.span("stage1"):
            run_stage1(engine, storage, job_id, job, weights_path, model_dir, mode, models)
    except WORKER_ERRORS as e:
        if mode.resume:
            raise  # AWS 모드에서는 고리가 오류 종류를 갈라 다시 돌리거나 failed로 바꾼다 (라-6)
        # 로컬 모드는 실패를 가르지 않는다 (나-7). 상태는 stills_running 그대로 두고 메시지를 남긴다
        print(f"오류: job {job_id}: {e}", flush=True)
        return False
    return True


# ---- 관리자 검수 박스 더 가리기 (06장 6.3, D-459·D-461·D-462) ----
def run_still_mask(engine: Engine, storage: Path, job_id: int, job, mode: Mode) -> None:
    """1단계가 가린 정지 장면에 검수 박스를 흐린 새 파일을 올린 뒤에 DB를 쓴다.

    원본 영상은 열지 않는다. still_frames.masked_s3_key는 이미 새 파일을 가리킬 수 있어 읽지 않고,
    늘 1단계 파일(stills/0.jpg)에서 시작한다. 그래서 다시 받아 두 번 돌려도 결과가 같다.
    """
    source_key = masked_still_key(job.video_id)
    s3_store.prepare_masked(mode.store, storage, source_key)
    boxes = db.read_review_boxes(engine, job_id)
    key = masked_review_still_key(job.video_id, len(boxes))
    mask_review_boxes(str(masked_path(storage, source_key)), boxes, str(masked_path(storage, key)))
    s3_store.upload_masked(mode.store, storage, key)

    if db.write_still_mask_result(engine, job_id, key):
        print(f"job {job_id}: 검수 박스 가리기 끝 (박스 {len(boxes)}개)", flush=True)
    else:
        print(f"job {job_id}: 상태가 still_masking이 아니라 결과를 쓰지 않았습니다", flush=True)


def handle_still_mask(engine: Engine, storage: Path, job_id: int, mode: Mode = LOCAL_MODE) -> bool:
    """still_mask 메시지 하나를 처리한다. True면 메시지를 지우고, False면 taken/에 남긴다.

    상태는 backend가 still_masking으로 바꿔 두었다. 워커는 시작할 때 상태를 바꾸지 않는다 (04장 4.4).
    """
    job = db.read_job(engine, job_id)
    if job is None or job.status != "still_masking":
        return True  # 이미 처리했거나 맡는 상태가 아니다

    print(f"job {job_id}: 검수 박스 가리기 시작", flush=True)
    try:
        run_still_mask(engine, storage, job_id, job, mode)
    except WORKER_ERRORS as e:
        if mode.resume:
            raise  # AWS 모드에서는 고리가 다시 돌리거나 failed로 바꾼다 (라-6)
        # 로컬 모드는 상태를 still_masking 그대로 두고 메시지를 남긴다
        print(f"오류: job {job_id}: {e}", flush=True)
        return False
    return True


# ---- 고리 ----
def handle_message(
    engine: Engine,
    storage: Path,
    job_id: int,
    kind: str,
    weights_path: str,
    model_dir: str,
    mode: Mode = LOCAL_MODE,
    models: Models | None = None,
) -> bool:
    """메시지 하나를 종류에 맞는 처리로 보낸다. True면 메시지를 지우고, False면 남긴다."""
    if kind == "stage1":
        return handle_stage1(engine, storage, job_id, weights_path, model_dir, mode, models)
    if kind == "still_mask":
        return handle_still_mask(engine, storage, job_id, mode)
    if kind == "stage2":
        return stage2.handle_stage2(engine, storage, job_id, weights_path, model_dir, mode, models)
    return stage2.handle_next_batch(engine, storage, job_id, model_dir, mode, models)


def poll_once(
    engine: Engine,
    storage: Path,
    weights_path: str,
    model_dir: str,
    models: Models | None = None,
    timing: Timing | None = None,
) -> bool:
    """로컬 모드: 가장 오래된 메시지 하나를 처리한다 (다-1). 메시지가 없으면 False다."""
    taken = folder_queue.take_oldest(queue_dir(storage))
    if taken is None:
        return False
    taken_path, job_id, kind = taken
    time.sleep(COMMIT_WAIT_SECONDS)

    def handle() -> bool:
        return handle_message(engine, storage, job_id, kind, weights_path, model_dir, models=models)

    # 폴더 큐에는 보낸 시각이 없다
    if timed_message(timing, job_id, kind, None, handle):
        folder_queue.delete_message(taken_path)
    return True


# ---- AWS 모드의 고리 (D-363 라-4·라-5·라-6) ----
def fail_job(engine: Engine, job_id: int, kind: str, failure_kind: str, message: str) -> None:
    """맡은 상태일 때만 failed로 바꾸고 한 줄 찍는다. error_message는 찍는 글과 같다 (임시)."""
    # db.fail_job은 상태 하나를 받는다. 맡은 상태마다 불러 맞는 하나가 바뀐다
    if any(
        db.fail_job(engine, job_id, status, failure_kind, message) for status in HELD_STATUS[kind]
    ):
        print(f"job {job_id}: failed ({failure_kind}): {message}", flush=True)
    else:
        print(f"job {job_id}: 맡은 상태가 아니라 failed로 바꾸지 않았다: {message}", flush=True)


def fail_if_over_limit(engine: Engine, job_id: int, kind: str, receive_count: int) -> bool:
    """받은 횟수가 상한을 넘었고 맡은 상태이면 failed로 바꾸고 True를 준다 (전이 13 ④).

    상한을 넘겨 다시 왔다는 것은 워커가 상한만큼 죽었다는 뜻이다.
    상태가 ready이면 failed로 바꾸지 않고 처리 없이 지우게 True를 준다 (D-439).
    다음 묶음을 준비하다 죽은 것인데, 그냥 처리하면 끝없이 다시 받아 같은 일을 되풀이한다.
    그 밖에 맡은 상태가 아니면(이미 끝났거나 아직 맡기 전) 평소대로 처리하게 False를 준다.
    """
    if receive_count <= RESUME_LIMIT:
        return False
    job = db.read_job(engine, job_id)
    if job is None:
        return False
    if job.status == "ready":
        print(
            f"job {job_id}: {kind}: 받은 횟수 {receive_count}가 상한 {RESUME_LIMIT}을 넘었다 "
            "(ready라 failed로 바꾸지 않고 지운다)",
            flush=True,
        )
        return True
    if job.status not in HELD_STATUS[kind]:
        return False
    message = f"{kind}: 받은 횟수 {receive_count}가 상한 {RESUME_LIMIT}을 넘었다"
    fail_job(engine, job_id, kind, FAILURE_DIED, message)
    return True


# 처리가 끝나면 그 작업이 디스크에 둔 파일을 지우는 메시지 종류 (D-472)
CLEAN_KINDS = ("stage2", "next_batch")


def clean_job_files(engine: Engine, storage: Path, job_id: int) -> None:
    """그 작업의 원본·작업 폴더·가린 파일을 디스크에서 지운다 (D-472).

    모두 버킷에 있어, 다음 묶음이나 이어서 하기는 필요한 것을 다시 받는다 (라-8·라-13).
    GPU가 늘 켜져 있으면 디스크가 비워지지 않아 파일이 끝없이 쌓인다.
    """
    job = db.read_job(engine, job_id)
    if job is None:
        return
    raw_video_path(storage, job.s3_key).unlink(missing_ok=True)
    shutil.rmtree(job_dir(storage, job_id), ignore_errors=True)
    shutil.rmtree(masked_video_dir(storage, job.video_id), ignore_errors=True)
    print(f"job {job_id}: 작업 파일을 지웠다", flush=True)


def handle_aws_message(
    engine: Engine,
    storage: Path,
    job_id: int,
    kind: str,
    receive_count: int,
    weights_path: str,
    model_dir: str,
    mode: Mode,
    models: Models | None = None,
) -> bool:
    """AWS 모드에서 메시지 하나를 처리한다. True면 지우고, False면 남겨 다시 전달되게 한다."""
    print(f"job {job_id}: {kind} 받음 (받은 횟수 {receive_count})", flush=True)
    if fail_if_over_limit(engine, job_id, kind, receive_count):
        return True
    try:
        done = handle_message(engine, storage, job_id, kind, weights_path, model_dir, mode, models)
    except (*WORKER_ERRORS, stage2.StoppedError) as e:
        # stage2.py는 멈춘 곳을 붙여 감싼 오류를 올린다. 종류는 원인으로 가른다
        cause = e.cause if isinstance(e, stage2.StoppedError) else e
        failure_kind = failure_kind_for(cause, receive_count)
        if failure_kind is None:
            print(
                f"오류: job {job_id}: {kind}: {e} (다시 돌린다, 받은 횟수 {receive_count})",
                flush=True,
            )
            return False
        fail_job(engine, job_id, kind, failure_kind, f"{kind}: {e}")
        return True
    if done and kind in CLEAN_KINDS:
        try:
            clean_job_files(engine, storage, job_id)
        except (OSError, SQLAlchemyError) as e:
            # 처리는 이미 끝났다. 여기서 죽으면 메시지가 남아 끝난 일을 다시 받는다. 못 지운 파일은 남길 뿐이다
            print(f"job {job_id}: 작업 파일을 지우지 못했다: {e}", flush=True)
    return done


def poll_aws_once(
    engine: Engine,
    storage: Path,
    sqs_client,
    queue_url: str,
    weights_path: str,
    model_dir: str,
    mode: Mode,
    wait_seconds: int = sqs_queue.LONG_POLL_SECONDS,
    models: Models | None = None,
    timing: Timing | None = None,
) -> bool:
    """SQS에서 메시지 하나를 받아 처리하고, 처리가 참이면 지운다 (라-4). 메시지가 없으면 False다.

    받기·지우기의 오류와 알려진 오류 밖의 예외는 잡지 않는다. 워커가 꺼지고 메시지는 다시 온다 (라-10).
    """
    received = sqs_queue.receive_one(sqs_client, queue_url, wait_seconds)
    if received is None:
        return False
    receipt_handle, job_id, kind, receive_count, sent_sec = received
    time.sleep(COMMIT_WAIT_SECONDS)

    def handle() -> bool:
        return handle_aws_message(
            engine, storage, job_id, kind, receive_count, weights_path, model_dir, mode, models
        )

    if timed_message(timing, job_id, kind, sent_sec, handle):
        sqs_queue.delete_message(sqs_client, queue_url, receipt_handle)
    return True


# ---- 자동 꺼짐 (D-365 마-3·마-4) ----
def aws_loop_once(
    poll: Callable[[], bool],
    has_gpu_work: Callable[[], bool],
    shutdown: Callable[[], bool],
    now: Callable[[], float],
    idle_minutes: int,
    idle_since: float,
) -> tuple[float, bool]:
    """AWS 모드 고리의 한 바퀴. (빈손이 시작된 시각, 워커를 끝낼지)를 준다.

    poll은 메시지를 받아 처리했으면 참, 빈손이면 거짓이다. idle_since는 워커가 켜진 때나
    마지막 처리가 끝난 때다. 시계(now)와 종료 명령(shutdown)은 테스트에서 가짜로 바꾼다.
    """
    if poll():
        return now(), False
    if not idle.idle_too_long(idle_minutes, idle_since, now()):
        return idle_since, False
    # 대기 시간이 지났다. 끄기 전에 SQS와 DB를 한 번 더 본다 (D-15 결정 4)
    if poll():
        return now(), False
    if has_gpu_work():
        # 백엔드가 GPU를 켜는 조건과 같다. 여기서 끄면 백엔드가 곧바로 다시 켠다
        print("자동 꺼짐: GPU가 필요한 작업이 DB에 있어 끄지 않는다", flush=True)
        return now(), False
    print(f"할 일이 없어 종료한다 (대기 시간 {idle_minutes}분)", flush=True)
    if shutdown():
        return idle_since, True
    # 끝내 버리면 워커도 없고 GPU도 꺼지지 않는다. 계속 받으며 대기 시간 뒤에 다시 해 본다 (마-4)
    print("오류: 종료 명령이 실패했다. 계속 받는다", flush=True)
    return now(), False


# ---- 진입점 ----
def open_worker_models(weights_path: str, model_dir: str) -> Models | None:
    """고리를 돌기 전에 모델을 한 번 연다 (D-445).

    못 열면 이유를 찍고 None을 준다. 그러면 전처럼 작업이 모델을 스스로 열다가 알려진 오류로 멈춘다.
    """
    try:
        models = open_models(weights_path, model_dir)
    except CHAIN_ERRORS as e:
        print(f"모델을 미리 열지 못했습니다. 작업마다 엽니다: {e}", flush=True)
        return None
    print("모델을 열었다 (YOLO 2, 얼굴·번호판 1)", flush=True)
    return models


def run_local(weights_path: str, model_dir: str) -> int:
    """로컬 모드: 폴더 큐를 계속 본다."""
    database_url = os.environ.get("DATABASE_URL")
    if not database_url:
        print("DATABASE_URL이 없습니다")
        return 1
    models = open_worker_models(weights_path, model_dir)
    engine = db.make_engine(database_url)
    storage = storage_root()
    print(f"워커 시작 (큐: {queue_dir(storage)})", flush=True)
    timing = read_timing(timing_dir(storage))
    try:
        while True:
            if not poll_once(engine, storage, weights_path, model_dir, models, timing):
                time.sleep(POLL_SECONDS)
    except KeyboardInterrupt:
        return 0


def run_aws(weights_path: str, model_dir: str) -> int:
    """AWS 모드: 설정을 모두 본 뒤에 클라이언트를 만들고 SQS를 계속 본다 (라-1)."""
    missing = [name for name in AWS_ENV_NAMES if not os.environ.get(name)]
    if missing:
        # 값은 찍지 않고 이름만 찍는다
        print(f"설정이 없습니다: {', '.join(missing)}")
        return 1
    try:
        idle_minutes = idle.read_idle_minutes(os.environ[idle.ENV_NAME])
    except idle.IdleSettingError as e:
        print(f"설정이 잘못됐습니다: {e}")
        return 1
    models = open_worker_models(weights_path, model_dir)
    region = os.environ["AWS_REGION"]
    bucket_prefix = os.environ["S3_BUCKET_PREFIX"]
    queue_url = os.environ["SQS_QUEUE_URL"]
    engine = db.make_engine(os.environ["DATABASE_URL"])
    storage = storage_root()
    sqs_client = boto3.client("sqs", region_name=region)
    store = S3Store(boto3.client("s3", region_name=region), bucket_prefix)
    # 다시 돌리기·이어서 하기는 AWS 모드에서만 켠다 (라-5·라-7)
    mode = Mode(store, resume=True)
    print(
        f"워커 시작 (aws, 대기열: {queue_url}, 버킷: {bucket_prefix}-raw·-masked·-analysis)",
        flush=True,
    )
    print(f"자동 꺼짐: {f'{idle_minutes}분' if idle_minutes else '끔'}", flush=True)
    timing = read_timing(aws_timing_dir())

    restart = False

    def poll() -> bool:
        nonlocal restart
        handled = poll_aws_once(
            engine,
            storage,
            sqs_client,
            queue_url,
            weights_path,
            model_dir,
            mode,
            models=models,
            timing=timing,
        )
        if handled:
            # 작업마다 쌓인 메모리가 기준을 넘으면 고리를 끝내 서비스가 워커를 다시 켜게 한다 (D-472)
            restart = memory.should_restart()
        return handled

    # time.monotonic은 뒤로 가지 않는 시계다 (서버 시각이 맞춰져도 대기 시간이 틀어지지 않는다)
    idle_since = time.monotonic()
    # 표본기는 기록을 켰을 때만 돈다. /proc와 nvidia-smi가 있는 AWS 모드에서만 켠다 (D-449 마)
    sampler = start_sampler(timing.folder) if timing is not None else None
    try:
        while True:
            # 메시지가 없으면 긴 폴링이 기다려 주므로 쉬지 않고 바로 다시 받는다 (라-4)
            idle_since, stop = aws_loop_once(
                poll,
                lambda: db.has_gpu_work(engine),
                idle.run_shutdown,
                time.monotonic,
                idle_minutes,
                idle_since,
            )
            if stop:
                # 0으로 끝나야 서비스가 워커를 다시 켜지 않는다 (마-4)
                return 0
            if restart:
                print("메모리 사용량이 기준을 넘어 워커를 다시 시작한다", flush=True)
                return memory.RESTART_EXIT_CODE
    except KeyboardInterrupt:
        return 0
    finally:
        stop_sampler(sampler)


def main(args: list[str]) -> int:
    """명령 인자 2개를 받아 APP_MODE에 맞는 고리를 돈다. 종료 코드를 준다."""
    if len(args) != 2:
        print("사용법: python -m pipeline.worker.main <YOLO 가중치> <비식별화 모델 폴더>")
        return 2
    app_mode = os.environ.get("APP_MODE")
    if app_mode == "local":
        return run_local(*args)
    if app_mode == "aws":
        return run_aws(*args)
    print("APP_MODE가 local 또는 aws일 때만 돕니다")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
