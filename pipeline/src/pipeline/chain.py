"""영상 하나와 입력 JSON 하나로 1~9단계의 명령을 차례로 돈다 (10-가, D-359). 명령의 진입점이다.

실행 (pipeline/ 폴더에서. --env-file이 .env의 OPENAI_API_KEY를 환경변수로 넣어 준다):
    uv run --env-file .env python -m pipeline.chain <영상> <입력 JSON> <YOLO 가중치> <비식별화 모델 폴더> <출력 폴더>

작업 셋을 차례로 돈다: 정지 장면 → 후보 탐지 + VLM → 상위 후보 가리기.
큐·DB 없이 출력 폴더 아래 단계별 폴더에 파일만 쓴다 (가-6).
어느 단계든 오류가 나면 그 자리에서 멈춘다. 이어서 하기는 없고 다시 돌리면 처음부터 한다 (가-5, 가-8).
"""

import json
import os
import sys
from dataclasses import dataclass

import openai

from pipeline.candidates.s1_base.crop import CropError
from pipeline.candidates.s1_base.inputs import InputError
from pipeline.candidates.s1_base.roi import RoiError
from pipeline.candidates.s3_tracks.channel_a import ModelError
from pipeline.candidates.s4_filter.filter_preview import PreviewError
from pipeline.candidates.s5_clips.flow_candidates import run_flow_detection
from pipeline.deidentify.clips import ClipError
from pipeline.deidentify.detect import DetectError, check_model_dir, load_detector, run_detect
from pipeline.deidentify.mask import MaskError, run_mask
from pipeline.deidentify.track import TrackError, run_track
from pipeline.still import StillError, open_yolo, run_still
from pipeline.timing import record
from pipeline.vlm.call import CallError
from pipeline.vlm.flow_score import OnDetected, run_flow_analysis
from pipeline.vlm.score import SCORES_NAME, OnAnswer, run_score

# CLI가 한 번에 가리는 후보 클립 수 (두 묶음). 후보군 목록·파싱 실패 목록 각각이다 (D-68, D-93).
# 워커는 이 값을 쓰지 않는다. 묶음 1 뒤에 ready로 바꾸고 이어서 묶음 2를 가린다 (D-439)
READY_CLIPS = 20

# 출력 폴더 아래의 단계별 폴더 (가-6). 가린 클립만 든 폴더와 가리기 전 화면이 든 폴더를 나눈다
DIR_STILL = "1_still"
DIR_TRACKS = "2_tracks"
DIR_FILTER = "3_filter"
DIR_CANDIDATES = "4_candidates"
DIR_SCORES = "5_scores"
DIR_DEID = "6_deid"
DIR_CLIPS = "7_clips"

# 앞 단계가 쓰고 뒤 단계가 읽는 파일의 이름 (04장 4.8)
CANDIDATES_NAME = "candidates.jsonl"
DEID_BOXES_NAME = "deid_boxes.jsonl"
MASK_BOXES_NAME = "mask_boxes.jsonl"
TRACKS_NAME = "tracks.jsonl"

# 여덟 명령의 진입점이 각자 잡던 오류를 모았다. 이 밖의 오류는 버그라 잡지 않는다
CHAIN_ERRORS = (
    InputError,
    CropError,
    RoiError,
    ModelError,
    PreviewError,
    StillError,
    ClipError,
    DetectError,
    TrackError,
    MaskError,
    CallError,
    FileNotFoundError,
)


@dataclass(frozen=True)
class Models:
    """워커가 시작할 때 한 번 열어 작업마다 다시 쓰는 모델 (D-445).

    YOLO는 처음 쓸 때의 설정(반정밀도 등)이 객체에 남아, 정지 장면과 채널 A가 하나씩 따로 쓴다.
    """

    still_yolo: object
    track_yolo: object
    detector: object


def open_models(weights_path: str, model_dir: str) -> Models:
    """모델 셋을 차례로 연다. 얼굴·번호판 모델은 여는 동안 환경 변수를 바꾸므로 동시에 열지 않는다."""
    check_model_dir(model_dir)
    detector, _ = load_detector(model_dir)
    return Models(open_yolo(weights_path), open_yolo(weights_path), detector)


def run_still_job(
    video_path: str,
    weights_path: str,
    model_dir: str,
    out_dir: str,
    models: Models | None = None,
) -> None:
    """작업 1: 정지 장면. 입력 JSON 없이 돈다 (실제 서비스에서는 입력보다 먼저다).

    models를 안 주면 작업 셋 모두 모델을 스스로 연다 (CLI).
    """
    run_still(
        video_path,
        weights_path,
        model_dir,
        os.path.join(out_dir, DIR_STILL),
        yolo=models.still_yolo if models else None,
        detector=models.detector if models else None,
    )


def run_detection_job(video_path: str, input_path: str, weights_path: str, out_dir: str) -> None:
    """작업 2의 앞 토막: 후보 탐지. 영상을 한 번 읽으며 트랙 빼기와 후보 확정까지 한다 (D-430)."""
    tracks_dir = os.path.join(out_dir, DIR_TRACKS)
    filter_dir = os.path.join(out_dir, DIR_FILTER)
    candidates_dir = os.path.join(out_dir, DIR_CANDIDATES)
    # 확인용 영상은 하나도 만들지 않는다 (가-2, D-425). 흐름 길은 영상을 만드는 인자가 아예 없다
    run_flow_detection(video_path, input_path, weights_path, tracks_dir, filter_dir, candidates_dir)


def run_score_job(
    video_path: str,
    input_path: str,
    out_dir: str,
    on_answer: OnAnswer | None = None,
    use_saved: bool = False,
) -> None:
    """작업 2의 뒤 토막: 후보 목록을 읽어 VLM 점수를 매긴다.

    AWS 모드의 워커는 후보 목록을 버킷에서 가져온 뒤 이 토막만 부른다 (D-363 라-12).
    """
    run_score(
        video_path,
        input_path,
        os.path.join(out_dir, DIR_CANDIDATES, CANDIDATES_NAME),
        os.path.join(out_dir, DIR_SCORES),
        on_answer,
        use_saved,
    )


def run_analysis_job(
    video_path: str,
    input_path: str,
    weights_path: str,
    out_dir: str,
    on_answer: OnAnswer | None = None,
    use_saved: bool = False,
    on_detected: OnDetected | None = None,
    models: Models | None = None,
) -> None:
    """작업 2: 후보 탐지 도중에 후보가 확정되는 대로 VLM 점수를 매긴다 (D-436).

    on_detected는 후보 파일을 쓴 직후에 불린다 (AWS 모드의 워커가 버킷에 올리는 데 쓴다).
    """
    run_flow_analysis(
        video_path,
        input_path,
        weights_path,
        os.path.join(out_dir, DIR_TRACKS),
        os.path.join(out_dir, DIR_FILTER),
        os.path.join(out_dir, DIR_CANDIDATES),
        os.path.join(out_dir, DIR_SCORES),
        on_answer,
        use_saved,
        on_detected,
        yolo=models.track_yolo if models else None,
    )


def read_scores(out_dir: str) -> list[dict]:
    """점수 파일의 줄 목록. 줄 순서가 후보 번호순이다 (첫 줄 = 후보 1)."""
    with open(os.path.join(out_dir, DIR_SCORES, SCORES_NAME)) as f:
        return [json.loads(line) for line in f if line.strip()]


def pick_top_candidates(score_rows: list[dict], top_n: int) -> list[int]:
    """가린 클립을 만들 후보 번호를 오름차순으로 준다 (가-3).

    rank는 목록(후보군·파싱 실패)마다 1부터라, rank만 보면 두 목록 각각의 상위 top_n개가 된다.
    """
    return [number for number, row in enumerate(score_rows, start=1) if row["rank"] <= top_n]


def run_masking_job(
    video_path: str,
    input_path: str,
    model_dir: str,
    out_dir: str,
    numbers: list[int],
    models: Models | None = None,
) -> None:
    """작업 3: 고른 후보의 얼굴·번호판 탐지 → 추적 → 가린 클립."""
    candidates_path = os.path.join(out_dir, DIR_CANDIDATES, CANDIDATES_NAME)
    deid_dir = os.path.join(out_dir, DIR_DEID)
    boxes_path = os.path.join(deid_dir, DEID_BOXES_NAME)
    mask_boxes_path = os.path.join(deid_dir, MASK_BOXES_NAME)
    # 기존 명령은 후보 번호를 "1,2,3" 꼴의 글로 받는다
    numbers_text = ",".join(str(n) for n in numbers)
    # 확인용 영상은 사람이 눈으로 볼 때만 쓴다. 작업 경로에서는 만들지 않는다 (D-438)
    with record.span("deid.detect"):
        run_detect(
            video_path,
            input_path,
            candidates_path,
            model_dir,
            deid_dir,
            numbers_text,
            write_preview=False,
            detector=models.detector if models else None,
        )
    tracks_path = os.path.join(out_dir, DIR_TRACKS, TRACKS_NAME)
    with record.span("deid.track"):
        run_track(video_path, model_dir, boxes_path, mask_boxes_path, tracks_path)
    with record.span("deid.mask"):
        run_mask(
            video_path,
            input_path,
            candidates_path,
            mask_boxes_path,
            os.path.join(out_dir, DIR_CLIPS),
            numbers_text,
        )


def run_chain(
    video_path: str, input_path: str, weights_path: str, model_dir: str, out_dir: str
) -> None:
    """작업 셋을 차례로 돈다. 오류는 잡지 않고 그대로 올린다."""
    print("[1/3] 정지 장면")
    run_still_job(video_path, weights_path, model_dir, out_dir)
    print("[2/3] 후보 탐지 + VLM")
    run_analysis_job(video_path, input_path, weights_path, out_dir)
    numbers = pick_top_candidates(read_scores(out_dir), READY_CLIPS)
    if not numbers:
        # 탐지 명령은 후보가 없으면 파일을 쓰지 않아 추적 명령이 죽는다. 후보 0개는 오류가 아니다 (가-4)
        print("후보 없음. 가린 클립을 만들지 않고 끝낸다")
        return
    print(f"[3/3] 상위 후보 가리기: 후보 {numbers}")
    run_masking_job(video_path, input_path, model_dir, out_dir, numbers)


def main(args: list[str]) -> int:
    """명령 인자 5개를 받아 돌리고 종료 코드를 준다."""
    if len(args) != 5:
        print(
            "사용법: python -m pipeline.chain"
            " <영상> <입력 JSON> <YOLO 가중치> <비식별화 모델 폴더> <출력 폴더>"
        )
        return 2
    try:
        run_chain(*args)
    except CHAIN_ERRORS as e:
        # 뒤 단계를 부르지 않고 멈춘다. 이미 쓴 파일은 지우지 않는다 (가-5)
        print(f"오류: {e}")
        return 1
    except openai.APIError as e:
        # 인증 실패·한도·서버 장애·타임아웃. VLM이 실패하면 가린 클립은 없다 (06장 6.12)
        print(f"오류: API 호출 실패 — {type(e).__name__}: {e}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
