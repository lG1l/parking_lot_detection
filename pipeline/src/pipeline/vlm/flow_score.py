"""작업 경로: 후보 탐지 도중에 후보가 확정되는 대로 VLM에 보낸다 (06장 6.5·6.6, D-436).

탐지가 푼 프레임을 쥐고 있다가(D-435) 후보가 확정되면 그 자리에서 맡긴다. 영상을 VLM용으로 다시
읽지 않고, 탐지가 도는 동안 호출도 함께 돈다. 추적 스레드는 쥔 프레임을 잡아 맡기기까지만 하고,
다시 풀기·요청 만들기·호출은 VLM 스레드가 한다.
보내는 프레임은 비식별화하지 않은 원본 크롭이라 파일로 쓰지 않는다 (불변 조건 3).
"""

import hashlib
import json
import os
import threading
from collections.abc import Callable

from pipeline.candidates.s1_base.inputs import load_input
from pipeline.candidates.s1_base.preview import video_size
from pipeline.candidates.s1_base.roi import build_roi
from pipeline.candidates.s3_tracks.track_preview import make_track_preview
from pipeline.candidates.s5_clips.candidate_list import CANDIDATES_FILE
from pipeline.candidates.s5_clips.flow_candidates import new_flow_judge, write_results
from pipeline.timing import record
from pipeline.vlm.call import KEY_ENV, CallError, Send, has_photo, make_send
from pipeline.vlm.frame_keep import (
    PATH_HELD,
    FrameKeep,
    FrameTaker,
    PendingFrames,
    chunk_crop_bytes,
    waiting_chunk_count,
)
from pipeline.vlm.frames import iter_candidate_frames, load_clips
from pipeline.vlm.request import MODEL, TOOL_NAME, build_request
from pipeline.vlm.score import OnAnswer, ScoreRun, write_ranked

# 후보 파일을 쓴 직후 부를 함수 (AWS 모드의 워커가 트랙 결과와 후보 목록을 버킷에 올리는 데 쓴다)
OnDetected = Callable[[], None]

CHECK_FILE = "flow_score_check.jsonl"
# 확인 도구의 가짜 호출이 돌려주는 답
_FAKE_ANSWER = {"reason": "확인용 가짜 답", "score": 0}


def finish_scores(
    run: ScoreRun,
    clips: list[tuple[float, float]],
    scores_dir: str,
    on_detected: OnDetected | None = None,
) -> None:
    """탐지 뒤 마무리: on_detected 부르기 → 남은 답 기다려 모으기 → 순위 → 점수 파일 쓰기.

    clips는 후보 목록 순서의 (시작, 끝)이다. on_detected를 모으기보다 먼저 부른다.
    VLM 오류로 끝나도 탐지 결과는 남아, 다시 돌 때 탐지를 건너뛸 수 있게 하려는 것이다.
    """
    if on_detected is not None:
        on_detected()
    with record.span("vlm.collect"):
        results = run.collect()
    write_ranked(clips, results, scores_dir)


def run_flow_analysis(
    video_path: str,
    input_path: str,
    weights_path: str,
    tracks_dir: str,
    filter_dir: str,
    candidates_dir: str,
    scores_dir: str,
    on_answer: OnAnswer | None = None,
    use_saved: bool = False,
    on_detected: OnDetected | None = None,
    send: Send | None = None,
    yolo=None,
) -> list[str]:
    """영상을 한 번 읽으며 후보를 확정하고, 확정되는 대로 VLM 점수를 받아 점수 파일까지 쓴다.

    send를 주지 않으면 환경변수의 키로 만든다. 후보마다 프레임을 꺼낸 경로를 번호순으로 돌려준다.
    yolo를 주면 채널 A가 모델을 열지 않고 그것을 쓴다 (D-445).
    """
    if send is None:
        # 키는 탐지 전에 본다. 키가 없는데 영상을 끝까지 읽지 않기 위해서다 (D-436 결정 7)
        key = os.environ.get(KEY_ENV)
        if not key:
            raise CallError(
                f"{KEY_ENV}가 없다. pipeline/.env에 넣고 'uv run --env-file .env …'로 실행한다"
            )
        send = make_send(key)
    size = video_size(video_path)
    data = load_input(input_path, *size)
    crop = build_roi(data, size).crop
    if has_photo(input_path):
        print("파손 사진은 아직 넣지 않는다")
    print(f"모델: {MODEL} · 후보가 확정되는 대로 보낸다")

    run = ScoreRun(send, scores_dir, on_answer, use_saved)
    paths: list[str] = []

    def on_pending(pending: PendingFrames) -> None:
        # 추적 스레드에서 불린다. 끝나지 않은 후보가 상한이면 여기서 기다린다
        paths.append(pending.path)
        run.submit(
            pending.number,
            pending.start_sec,
            pending.end_sec,
            pending.frame_count,
            lambda: build_request(pending.make(), data, crop.rect),
            pending.path,
        )

    keep = FrameKeep(decoder_count=waiting_chunk_count(chunk_crop_bytes(crop)))
    flow = new_flow_judge(data, size, FrameTaker(keep, video_path, data, crop.rect, on_pending))
    try:
        make_track_preview(
            video_path,
            input_path,
            weights_path,
            tracks_dir,
            None,
            make_video=False,
            watcher=flow,
            crop_keeper=keep,
            yolo=yolo,
        )
        write_results(flow, tracks_dir, filter_dir, candidates_dir)
    except BaseException:
        # 탐지가 멈춰도 이미 맡긴 호출의 답은 적히게 기다린 뒤 올린다. 후보 파일은 쓰지 않았다
        run.close()
        raise
    held = sum(path == PATH_HELD for path in paths)
    print(f"프레임을 꺼낸 경로: 쥐는 경로 {held}개 · 다시 푸는 경로 {len(paths) - held}개")
    clips = load_clips(os.path.join(candidates_dir, CANDIDATES_FILE))
    finish_scores(run, clips, scores_dir, on_detected)
    return paths


def _request_digest(request: dict) -> str:
    """요청을 견줄 값. 요청에는 원본 크롭이 들어 있어 해시만 남긴다 (불변 조건 3)."""
    return hashlib.sha1(json.dumps(request, sort_keys=True).encode()).hexdigest()


def check_flow_score(video_path: str, input_path: str, weights_path: str, out_dir: str) -> None:
    """확인 명령: 작업 경로가 보낸 요청이 기존 방식의 요청과 같은지 견줘 쓴다 (D-436).

    키도 네트워크도 쓰지 않는다. 가짜 호출이 받은 요청의 해시와 그때 탐지가 끝났는지를 적는다.
    그 실행이 쓴 후보 목록으로 기존 방식(iter_candidate_frames + build_request)의 요청을 만들어
    후보마다 견준다. 결과는 out_dir의 flow_score_check.jsonl이다.
    """
    # chain이 이 모듈을 불러오므로 맨 위에서 불러오면 서로 물린다
    from pipeline.chain import DIR_CANDIDATES, DIR_FILTER, DIR_SCORES, DIR_TRACKS

    detected = threading.Event()
    # 요청 해시 → 그 요청을 받았을 때 탐지가 끝나기 전이었는가
    sent: dict[str, bool] = {}
    arguments = json.dumps(_FAKE_ANSWER, ensure_ascii=False)
    message = {"tool_calls": [{"function": {"name": TOOL_NAME, "arguments": arguments}}]}

    def fake_send(request: dict) -> dict:
        sent[_request_digest(request)] = not detected.is_set()
        return {"choices": [{"message": message}]}

    candidates_dir = os.path.join(out_dir, DIR_CANDIDATES)
    paths = run_flow_analysis(
        video_path,
        input_path,
        weights_path,
        os.path.join(out_dir, DIR_TRACKS),
        os.path.join(out_dir, DIR_FILTER),
        candidates_dir,
        os.path.join(out_dir, DIR_SCORES),
        on_detected=detected.set,
        send=fake_send,
    )

    size = video_size(video_path)
    data = load_input(input_path, *size)
    crop_rect = build_roi(data, size).crop.rect
    candidates_path = os.path.join(candidates_dir, CANDIDATES_FILE)
    lines = []
    for candidate in iter_candidate_frames(video_path, input_path, candidates_path):
        digest = _request_digest(build_request(candidate, data, crop_rect))
        lines.append(
            {
                "number": candidate.number,
                "start_sec": candidate.start_sec,
                "end_sec": candidate.end_sec,
                "path": paths[candidate.number - 1],
                "same_request": digest in sent,
                # 같은 요청을 못 찾았으면 언제 보냈는지도 모른다
                "sent_before_end": sent.get(digest),
            }
        )
    with open(os.path.join(out_dir, CHECK_FILE), "w", encoding="utf-8") as f:
        f.writelines(json.dumps(line, ensure_ascii=False) + "\n" for line in lines)
    same = sum(line["same_request"] for line in lines)
    before = sum(bool(line["sent_before_end"]) for line in lines)
    print(
        f"후보 {len(lines)}개 · 기존 방식과 같은 요청 {same}개 · 탐지가 끝나기 전에 보낸 것 {before}개"
    )
