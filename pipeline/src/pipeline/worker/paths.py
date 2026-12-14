"""워커가 읽고 쓰는 자리 (04장 4.9, D-361·D-362 "읽고 쓰는 자리"). 로컬 모드의 폴더 경로다.

main.py와 stage2.py가 함께 쓴다.
"""

import os
from pathlib import Path


def storage_root() -> Path:
    """local_storage 폴더. LOCAL_STORAGE_DIR이 비면 저장소 루트의 local_storage/다 (backend와 같다)."""
    configured = os.environ.get("LOCAL_STORAGE_DIR")
    if configured:
        return Path(configured)
    # 이 파일은 <저장소 루트>/pipeline/src/pipeline/worker/paths.py다
    return Path(__file__).resolve().parents[4] / "local_storage"


def queue_dir(storage: Path) -> Path:
    """backend가 메시지를 넣는 큐 폴더."""
    return storage / "scratch" / "backend" / "queue"


def raw_video_path(storage: Path, s3_key: str) -> Path:
    """원본 영상의 자리. s3_key는 videos.s3_key다."""
    return storage / "raw" / s3_key


def masked_still_key(video_id: int) -> str:
    """가린 정지 장면의 키 (still_frames.masked_s3_key)."""
    return f"videos/{video_id}/stills/0.jpg"


def masked_review_still_key(video_id: int, box_count: int) -> str:
    """관리자 검수 박스를 더 가린 정지 장면의 키 (D-461). box_count는 가린 박스 개수다."""
    return f"videos/{video_id}/stills/0_r{box_count}.jpg"


def masked_path(storage: Path, key: str) -> Path:
    """마스킹본 키의 자리. 화면이 보는 파일이다."""
    return storage / "masked" / key


def masked_video_dir(storage: Path, video_id: int) -> Path:
    """그 영상의 마스킹본(정지 장면·클립)이 모인 폴더. 키가 모두 videos/{video_id}/로 시작한다."""
    return storage / "masked" / "videos" / str(video_id)


def job_dir(storage: Path, job_id: int) -> Path:
    """작업 폴더. 가리기 전 화면(0_check.jpg)이 있어 masked/ 밖에 둔다 (나-9)."""
    return storage / "scratch" / "pipeline" / "worker" / "jobs" / str(job_id)


def timing_dir(storage: Path) -> Path:
    """로컬 모드에서 처리 시간 기록을 두는 폴더 (D-449 다)."""
    return storage / "scratch" / "pipeline" / "timing"


def aws_timing_dir() -> Path:
    """AWS 모드에서 처리 시간 기록을 두는 폴더. 워커를 돌리는 사용자의 홈 아래다 (D-449 다).

    저장소 폴더 밖이라 배포가 저장소를 새로 받아도 지워지지 않는다.
    """
    return Path.home() / "timing"


def masked_clip_key(video_id: int, clip_id: int) -> str:
    """가린 후보 클립의 키 (candidate_clips.masked_s3_key). clip_id는 클립 행의 id다."""
    return f"videos/{video_id}/clips/{clip_id}.mp4"
