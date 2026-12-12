"""AWS 모드의 S3 읽기·쓰기 (10-라, D-363 라-8·라-9). 로컬 모드에서는 아무 일도 하지 않는다.

함수가 모두 첫 인자로 store를 받는다. store가 None이면 로컬 모드다:
원본과 가린 파일이 이미 로컬 폴더에 있으므로 준비·올리기는 아무 일도 하지 않고, 가져오기는 늘 거짓이다.
버킷 이름은 backend와 같다 (<S3_BUCKET_PREFIX>-raw·-masked·-analysis, 04장 4.9).
"""

from dataclasses import dataclass
from pathlib import Path

from boto3.exceptions import S3UploadFailedError
from botocore.exceptions import BotoCoreError, ClientError

from pipeline.worker.paths import masked_path, raw_video_path

# 버킷 이름의 뒷부분 (04장 4.9)
RAW_SUFFIX = "-raw"
MASKED_SUFFIX = "-masked"
ANALYSIS_SUFFIX = "-analysis"

# S3가 "그 키의 객체가 없다"고 답할 때의 오류 코드. 내려받기는 먼저 객체 정보를 물어 404를 받는다
MISSING_CODES = ("404", "NoSuchKey")


@dataclass(frozen=True)
class S3Store:
    """AWS 모드의 저장소 설정. client는 main.py가 만든 boto3 S3 클라이언트다."""

    client: object
    bucket_prefix: str


@dataclass(frozen=True)
class Mode:
    """처리 함수에 넘기는 모드 설정. 기본값은 로컬 모드다 (저장소 없음, 이어서 하기 끔).

    resume이 참이면 다시 받은 작업을 저장한 곳부터 잇는다 (라-7). AWS 모드에서만 켠다.
    """

    store: S3Store | None = None
    resume: bool = False


LOCAL_MODE = Mode()


class RawObjectMissing(Exception):
    """원본 버킷에 그 키의 객체가 없을 때. 다시 해도 같으므로 입력 오류다 (라-6)."""


# S3 내려받기·올리기에서 나는 알려진 오류 (라-6). 올리기 실패는 boto3가 따로 만든 오류로 온다
S3_ERRORS = (ClientError, BotoCoreError, S3UploadFailedError, RawObjectMissing)


def candidates_key(video_id: int) -> str:
    """분석 결과 버킷에 두는 후보 목록의 키 (라-9)."""
    return f"videos/{video_id}/candidates.jsonl"


def tracks_key(video_id: int) -> str:
    """분석 결과 버킷에 두는 트랙 결과 파일의 키. 클립을 만들 때 사람 전체를 가리는 데 쓴다."""
    return f"videos/{video_id}/tracks.jsonl"


def answers_key(video_id: int) -> str:
    """분석 결과 버킷에 두는 VLM 답 파일의 키 (라-9)."""
    return f"videos/{video_id}/vlm_answers.jsonl"


def _is_missing(error: ClientError) -> bool:
    """S3 오류가 "객체 없음"인지 본다."""
    return error.response["Error"]["Code"] in MISSING_CODES


def prepare_raw(store: S3Store | None, storage: Path, s3_key: str) -> None:
    """원본을 raw/{s3_key}에 준비한다. 이미 있으면 다시 받지 않는다 (라-8).

    boto3는 임시 이름으로 받은 뒤 이름을 바꾸므로, 파일이 있으면 다 받은 것이다.
    """
    if store is None:
        return
    path = raw_video_path(storage, s3_key)
    if path.is_file():
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        store.client.download_file(store.bucket_prefix + RAW_SUFFIX, s3_key, str(path))
    except ClientError as e:
        if _is_missing(e):
            raise RawObjectMissing(f"원본 버킷에 객체가 없습니다: {s3_key}") from e
        raise


def prepare_masked(store: S3Store | None, storage: Path, key: str) -> None:
    """가린 파일을 masked/{key}에 준비한다. 이미 있으면 다시 받지 않는다 (D-459).

    그 자리의 파일은 워커가 버킷에 올린 것과 같은 파일이다. 없을 때만 가린 결과 버킷에서 받는다.
    """
    if store is None:
        return
    path = masked_path(storage, key)
    if path.is_file():
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    store.client.download_file(store.bucket_prefix + MASKED_SUFFIX, key, str(path))


def upload_masked(store: S3Store | None, storage: Path, key: str) -> None:
    """masked/{key}에 둔 가린 파일을 가린 결과 버킷의 같은 키로 올린다 (라-8)."""
    if store is None:
        return
    path = masked_path(storage, key)
    store.client.upload_file(str(path), store.bucket_prefix + MASKED_SUFFIX, key)


def upload_resume_file(store: S3Store | None, path: Path, key: str) -> None:
    """이어서 하기용 파일(후보 목록·트랙 결과·VLM 답)을 분석 결과 버킷에 올린다 (라-9)."""
    if store is None:
        return
    store.client.upload_file(str(path), store.bucket_prefix + ANALYSIS_SUFFIX, key)


def fetch_resume_file(store: S3Store | None, key: str, path: Path) -> bool:
    """이어서 하기용 파일이 분석 결과 버킷에 있으면 path로 내려받고 참을 준다. 없으면 거짓이다.

    작업 폴더에 같은 파일이 있어도 덮어쓴다. 버킷에 있는 것이 기준이다 (라-9).
    """
    if store is None:
        return False
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        store.client.download_file(store.bucket_prefix + ANALYSIS_SUFFIX, key, str(path))
    except ClientError as e:
        if _is_missing(e):
            return False
        raise
    return True
