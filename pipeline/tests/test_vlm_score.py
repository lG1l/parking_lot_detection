import json
import threading

import httpx
import numpy as np
import openai
import pytest

from pipeline.candidates.s1_base.inputs import AnalysisInput
from pipeline.vlm.frames import CandidateFrames, VlmFrame
from pipeline.vlm.request import SCORE_MAX, TOOL_NAME, build_request
from pipeline.vlm.score import (
    ANSWERS_NAME,
    LIST_MAIN,
    LIST_PARSE_FAILED,
    MAX_API_ERROR_CALLS,
    MAX_FORMAT_CALLS,
    RATE_LIMIT_WAIT_SEC,
    rank_scores,
    score_candidate,
    score_candidates,
)

CROP_RECT = (470, 232, 1765, 960)
# 처리 시간 기록기를 연 채로 돌린다 (D-449)
pytestmark = pytest.mark.usefixtures("timing_lines")

BLACK = np.zeros((8, 8, 3), dtype=np.uint8)


def _request() -> dict:
    data = AnalysisInput(
        vehicle_bbox=(715, 452, 1259, 729),
        visible=True,
        damage_bbox=(864, 592, 1027, 659),
        floor_corners=[(732, 723), (956, 743), (1273, 641), (1027, 638)],
        front_edge=0,
        damage_edges=[1],
        description=None,
    )
    candidate = CandidateFrames(1, 38.7, 50.5, guide=BLACK, frames=[VlmFrame(1, 38.705, BLACK)])
    return build_request(candidate, data, CROP_RECT)


def _response(arguments: str | None) -> dict:
    """가짜 응답. arguments가 None이면 도구 호출이 없는 응답이다."""
    calls = (
        None if arguments is None else [{"function": {"name": TOOL_NAME, "arguments": arguments}}]
    )
    message = {"role": "assistant", "content": None, "tool_calls": calls}
    return {"choices": [{"finish_reason": "tool_calls", "message": message}]}


class FakeSend:
    """받은 요청을 기억하고 가짜 응답을 차례로 내준다. 응답이 하나면 그것을 계속 내준다."""

    def __init__(self, responses: list[dict]):
        self.responses = responses
        self.requests: list[dict] = []

    def __call__(self, request: dict) -> dict:
        self.requests.append(request)
        response = self.responses[min(len(self.requests), len(self.responses)) - 1]
        # 응답 자리에 오류를 넣으면 그 차례에 올린다 (API 오류 흉내)
        if isinstance(response, Exception):
            raise response
        return response


_HTTP_REQUEST = httpx.Request("POST", "https://api.openai.com/v1/responses")


def _api_error(error_class, status_code: int) -> openai.APIStatusError:
    """상태 코드가 있는 가짜 API 오류 (429·5xx·401)."""
    response = httpx.Response(status_code, request=_HTTP_REQUEST)
    return error_class("가짜 오류", response=response, body=None)


class FakeSleep:
    """실제로 쉬지 않고 쉬라고 받은 초만 기억한다."""

    def __init__(self):
        self.waits: list[float] = []

    def __call__(self, seconds: float) -> None:
        self.waits.append(seconds)


def _last_text(request: dict) -> str:
    """사용자 내용의 맨 끝 조각의 글. 이미지면 빈 글이다."""
    return request["messages"][1]["content"][-1].get("text", "")


def test_순위는_점수_내림차순이고_동점은_먼저_일어난_순이다():
    clips = [(10.0, 15.0), (20.0, 25.0), (30.0, 35.0), (40.0, 45.0), (50.0, 55.0)]
    scores = [(40, "가"), (None, None), (70, "다"), (40, "라"), (None, None)]
    rows = rank_scores(clips, scores)
    # 결과의 순서는 후보 번호순 그대로다
    assert [r["start_sec"] for r in rows] == [10.0, 20.0, 30.0, 40.0, 50.0]
    assert [r["list_kind"] for r in rows] == [
        LIST_MAIN,
        LIST_PARSE_FAILED,
        LIST_MAIN,
        LIST_MAIN,
        LIST_PARSE_FAILED,
    ]
    assert [r["rank"] for r in rows] == [2, 1, 1, 3, 2]
    assert list(rows[0]) == ["start_sec", "end_sec", "vlm_score", "list_kind", "rank", "reason"]


def test_후보가_없거나_모두_끝내_실패한_경우():
    assert rank_scores([], []) == []
    rows = rank_scores([(10.0, 15.0), (20.0, 25.0)], [(None, None), (None, None)])
    assert [r["list_kind"] for r in rows] == [LIST_PARSE_FAILED, LIST_PARSE_FAILED]
    assert [r["rank"] for r in rows] == [1, 2]
    assert all(r["vlm_score"] is None and r["reason"] is None for r in rows)


def test_형식_오류면_오류_글을_붙여_다시_부른다():
    request = _request()
    send = FakeSend([_response(None), _response(json.dumps({"reason": "근거", "score": 35}))])
    result = score_candidate(request, send)
    assert len(send.requests) == 2
    assert (result.score, result.reason, result.calls, result.format_errors) == (35, "근거", 2, 1)
    assert "응답에 도구 호출이 없다" in _last_text(send.requests[1])
    assert "형식에 맞지 않았다" not in _last_text(send.requests[0])
    assert "형식에 맞지 않았다" not in _last_text(request)


def test_계속_형식_오류면_최대_호출_수에서_멈추고_점수가_없다():
    send = FakeSend([_response(json.dumps({"reason": "근거", "score": SCORE_MAX + 1}))])
    result = score_candidate(_request(), send)
    assert len(send.requests) == MAX_FORMAT_CALLS
    assert result.score is None and result.reason is None
    assert result.format_errors == MAX_FORMAT_CALLS


# 답 저장 테스트의 후보 셋 (시작, 끝)
CLIPS = [(12.0, 22.0), (30.0, 40.0), (50.0, 60.0)]


def _candidates() -> list[CandidateFrames]:
    return [
        CandidateFrames(number, start, end, guide=BLACK, frames=[VlmFrame(1, start, BLACK)])
        for number, (start, end) in enumerate(CLIPS, start=1)
    ]


def _answers(tmp_path) -> list[dict]:
    lines = (tmp_path / ANSWERS_NAME).read_text().splitlines()
    return [json.loads(line) for line in lines]


def _clips(answers: list[dict]) -> list[tuple[float, float]]:
    """답 줄들의 구간. 답 파일의 줄 순서는 끝난 순서라 정렬해서 견준다 (D-436)."""
    return sorted((a["start_sec"], a["end_sec"]) for a in answers)


def _numbered_request(candidate: CandidateFrames) -> dict:
    """가짜 호출이 어느 후보의 요청인지 알아보게 후보 번호만 담는다."""
    return {"number": candidate.number}


def test_한도_초과_뒤에_답이_오면_쉬고_다시_보내_점수를_받는다():
    good = _response(json.dumps({"reason": "닿는다", "score": 80}))
    send = FakeSend([_api_error(openai.RateLimitError, 429), good])
    sleep = FakeSleep()
    result = score_candidate(_request(), send, sleep=sleep)
    assert (result.score, result.calls, result.format_errors) == (80, 1, 0)
    assert len(send.requests) == 2
    assert sleep.waits == [RATE_LIMIT_WAIT_SEC]


def test_서버_오류가_이어지면_최대_호출_수에서_오류가_올라오고_쉬지_않는다():
    send = FakeSend([_api_error(openai.InternalServerError, 500)])
    sleep = FakeSleep()
    with pytest.raises(openai.InternalServerError):
        score_candidate(_request(), send, sleep=sleep)
    assert len(send.requests) == MAX_API_ERROR_CALLS
    assert sleep.waits == []


def test_인증_실패는_다시_보내지_않고_바로_올라온다():
    send = FakeSend([_api_error(openai.AuthenticationError, 401)])
    sleep = FakeSleep()
    with pytest.raises(openai.AuthenticationError):
        score_candidate(_request(), send, sleep=sleep)
    assert len(send.requests) == 1
    assert sleep.waits == []


def test_형식_오류와_API_오류는_따로_센다():
    bad = _response(None)
    good = _response(json.dumps({"reason": "닿는다", "score": 80}))
    limited = _api_error(openai.RateLimitError, 429)
    # 형식 오류 2번 뒤, 세 번째 호출이 한도 초과 2번을 넘기고 답을 받는다
    send = FakeSend([bad, bad, limited, limited, good])
    sleep = FakeSleep()
    result = score_candidate(_request(), send, sleep=sleep)
    assert (result.score, result.calls, result.format_errors) == (80, 3, 2)
    assert len(send.requests) == 5
    assert sleep.waits == [RATE_LIMIT_WAIT_SEC] * 2


def test_끝나는_순서가_달라도_결과는_번호순이다(tmp_path, timing_lines):
    others_written = threading.Event()
    written = []

    def on_answer(path: str) -> None:
        written.append(path)
        if len(written) == 2:
            others_written.set()

    def send(request: dict) -> dict:
        number = request["number"]
        if number == 1:
            # 후보 1의 답을 맨 나중에 준다: 후보 2·3의 답이 적힐 때까지 기다린다
            assert others_written.wait(timeout=10)
        return _response(json.dumps({"reason": f"후보 {number}", "score": number * 10}))

    results = score_candidates(_candidates(), 3, _numbered_request, send, str(tmp_path), on_answer)
    assert [r.score for r in results] == [10, 20, 30]
    answers = _answers(tmp_path)
    assert answers[-1]["vlm_score"] == 10  # 후보 1이 맨 나중에 적혔다
    assert _clips(answers) == CLIPS
    # 처리 시간 기록: 후보마다 구간 이름 하나에 한 줄이고 후보 번호가 붙는다 (D-449)
    lines = timing_lines()
    for name in ("vlm.slot_wait", "vlm.request", "vlm.call", "vlm.write"):
        assert sorted(line["cand"] for line in lines if line["name"] == name) == [1, 2, 3]


def test_한_후보가_오류여도_나머지_답은_남고_모을_때_오류가_올라온다(tmp_path):
    uploaded = []

    def send(request: dict) -> dict:
        if request["number"] == 2:
            raise TimeoutError("둘째 후보에서 API가 답하지 않는다")
        return _response(json.dumps({"reason": "근거", "score": 7}))

    with pytest.raises(TimeoutError):
        score_candidates(_candidates(), 3, _numbered_request, send, str(tmp_path), uploaded.append)
    assert _clips(_answers(tmp_path)) == [CLIPS[0], CLIPS[2]]
    assert uploaded == [str(tmp_path / ANSWERS_NAME)] * 2


@pytest.mark.parametrize(("use_saved", "expected_calls"), [(True, 1), (False, 3)])
def test_저장된_답_쓰기를_켜면_답이_있는_후보를_부르지_않는다(tmp_path, use_saved, expected_calls):
    saved = [
        {"start_sec": 12.0, "end_sec": 22.0, "vlm_score": 7, "reason": "앞서 받은 근거"},
        {"start_sec": 30.0, "end_sec": 40.0, "vlm_score": None, "reason": None},  # 형식 실패
    ]
    (tmp_path / ANSWERS_NAME).write_text("".join(json.dumps(row) + "\n" for row in saved))
    send = FakeSend([_response(json.dumps({"reason": "새 근거", "score": 3}))])
    built = []

    def to_request(candidate: CandidateFrames) -> dict:
        built.append(candidate.number)
        return _request()

    results = score_candidates(
        _candidates(), 3, to_request, send, str(tmp_path), use_saved=use_saved
    )
    assert len(send.requests) == expected_calls
    # 답이 있는 후보는 요청도 만들지 않는다
    assert len(built) == expected_calls
    # 켬이든 끔이든 답 파일에는 후보마다 한 줄씩 있다
    assert _clips(_answers(tmp_path)) == CLIPS

    rows = rank_scores(CLIPS, [(r.score, r.reason) for r in results])
    if use_saved:
        assert [r["vlm_score"] for r in rows] == [7, None, 3]
        assert [r["list_kind"] for r in rows] == [LIST_MAIN, LIST_PARSE_FAILED, LIST_MAIN]
        assert rows[0]["reason"] == "앞서 받은 근거"
    else:
        assert [r["vlm_score"] for r in rows] == [3, 3, 3]
