"""pipeline 워커의 진입점 (10-나·10-다, D-361·D-362). 로컬 모드의 폴더 큐에서 메시지를 받아 처리한다.

stage1 메시지는 이 파일이, stage2·next_batch 메시지는 stage2.py가 처리한다.

실행 (pipeline/ 폴더에서. APP_MODE·DATABASE_URL은 backend/.env와 같은 값이다. Ctrl+C로 끝낸다.
stage2는 VLM을 부르므로 --env-file로 .env의 LLM_API_KEY를 넣어 준다):
    uv run --env-file .env python -m pipeline.worker.main <YOLO 가중치> <비식별화 모델 폴더>

쓰는 자리와 순서는 backend의 가짜 워커(backend/local/fake_worker.py)와 같다.
이 워커와 가짜 워커는 같은 큐를 보므로 함께 켜지 않는다.
"""

import json
import os
import shutil
import sys
import time
from pathlib import Path

import cv2
import openai
from sqlalchemy import Engine

from pipeline.chain import CHAIN_ERRORS, DIR_STILL, run_still_job
from pipeline.worker import db, folder_queue, stage2
from pipeline.worker.paths import (
    job_dir,
    masked_path,
    masked_still_key,
    queue_dir,
    raw_video_path,
    storage_root,
)
from pipeline.worker.s3_store import RawObjectMissing

# 큐에 메시지가 없을 때 다시 보기까지 쉬는 시간 (초). 가짜 워커와 같다
POLL_SECONDS = 1

# 정지 장면 작업이 작업 폴더의 1_still/ 아래에 쓰는 파일 이름 (still.py)
DETECTIONS_NAME = "detections.json"
MASKED_STILL_NAME = "0.jpg"


class VideoInfoError(Exception):
    """영상의 폭·높이·fps·프레임 수를 읽지 못했을 때."""


# 알려진 오류. 이 밖의 예외는 버그라 잡지 않는다 (나-7)
WORKER_ERRORS = (*CHAIN_ERRORS, VideoInfoError)

# 죽은 작업 이어서 하기 상한 (01장 1.6, D-94). 처음 돌린 것까지 이만큼 돌리고, 그다음에 받으면 failed다
RESUME_LIMIT = 3

# analysis_jobs.failure_kind에 적는 값 (04장 4.4 전이 13, D-112)
FAILURE_INPUT = "input_error"
FAILURE_VLM = "vlm_outage"
FAILURE_DIED = "worker_died"

# 다시 해도 같은 오류 (라-6). 원본이 없거나 영상을 못 읽는 것, API의 인증 실패(401)·요청 거절(400)이다
INPUT_ERRORS = (RawObjectMissing, VideoInfoError)
SAME_AGAIN_VLM_ERRORS = (openai.AuthenticationError, openai.BadRequestError)


def failure_kind_for(error: Exception, receive_count: int) -> str | None:
    """알려진 오류와 받은 횟수로 failed의 종류를 정한다. None이면 다시 돌린다 (라-6, AWS 모드).

    다시 해도 같은 오류는 받은 횟수와 상관없이 바로 failed다.
    그 밖은 마지막 차례(받은 횟수가 상한)에 났을 때만 failed다.
    """
    if isinstance(error, INPUT_ERRORS):
        return FAILURE_INPUT
    if isinstance(error, SAME_AGAIN_VLM_ERRORS):
        return FAILURE_VLM
    if receive_count < RESUME_LIMIT:
        return None
    if isinstance(error, openai.APIError):
        return FAILURE_VLM
    return FAILURE_DIED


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
    engine: Engine, storage: Path, job_id: int, job, weights_path: str, model_dir: str
) -> None:
    """정지 장면을 만들고, 가린 화면을 masked/에 둔 뒤에 DB에 결과를 쓴다 (나-5).

    파일이 먼저여야 상태가 stage1_done일 때 화면이 볼 파일이 있다.
    """
    video_path = str(raw_video_path(storage, job.s3_key))
    out_dir = job_dir(storage, job_id)
    run_still_job(video_path, weights_path, model_dir, str(out_dir))
    video_info = read_video_info(video_path)
    detections = json.loads((out_dir / DIR_STILL / DETECTIONS_NAME).read_text())

    key = masked_still_key(job.video_id)
    target = masked_path(storage, key)
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(out_dir / DIR_STILL / MASKED_STILL_NAME, target)

    if db.write_stage1_result(engine, job_id, job.video_id, video_info, key, detections):
        print(f"job {job_id}: 1단계 끝 (차량 {len(detections)}대)", flush=True)
    else:
        print(f"job {job_id}: 상태가 stills_running이 아니라 결과를 쓰지 않았습니다", flush=True)


def handle_stage1(
    engine: Engine, storage: Path, job_id: int, weights_path: str, model_dir: str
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
        run_stage1(engine, storage, job_id, job, weights_path, model_dir)
    except WORKER_ERRORS as e:
        # 실패를 가르지 않는다 (임시, 나-7). 상태는 stills_running 그대로 두고 메시지를 남긴다
        print(f"오류: job {job_id}: {e}", flush=True)
        return False
    return True


# ---- 고리 ----
def handle_message(
    engine: Engine, storage: Path, job_id: int, kind: str, weights_path: str, model_dir: str
) -> bool:
    """메시지 하나를 종류에 맞는 처리로 보낸다. True면 메시지를 지우고, False면 taken/에 남긴다."""
    if kind == "stage1":
        return handle_stage1(engine, storage, job_id, weights_path, model_dir)
    if kind == "stage2":
        return stage2.handle_stage2(engine, storage, job_id, weights_path, model_dir)
    return stage2.handle_next_batch(engine, storage, job_id, model_dir)


def poll_once(engine: Engine, storage: Path, weights_path: str, model_dir: str) -> bool:
    """가장 오래된 메시지 하나를 처리한다 (다-1). 메시지가 없으면 False다."""
    taken = folder_queue.take_oldest(queue_dir(storage))
    if taken is None:
        return False
    taken_path, job_id, kind = taken
    if handle_message(engine, storage, job_id, kind, weights_path, model_dir):
        folder_queue.delete_message(taken_path)
    return True


def main(args: list[str]) -> int:
    """명령 인자 2개를 받아 큐를 계속 본다. 종료 코드를 준다."""
    if len(args) != 2:
        print("사용법: python -m pipeline.worker.main <YOLO 가중치> <비식별화 모델 폴더>")
        return 2
    if os.environ.get("APP_MODE") != "local":
        # aws 모드(SQS·S3)는 10-라에서 만든다 (나-3)
        print("APP_MODE=local일 때만 돕니다")
        return 1
    database_url = os.environ.get("DATABASE_URL")
    if not database_url:
        print("DATABASE_URL이 없습니다")
        return 1
    weights_path, model_dir = args
    engine = db.make_engine(database_url)
    storage = storage_root()
    print(f"워커 시작 (큐: {queue_dir(storage)})", flush=True)
    try:
        while True:
            if not poll_once(engine, storage, weights_path, model_dir):
                time.sleep(POLL_SECONDS)
    except KeyboardInterrupt:
        return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
