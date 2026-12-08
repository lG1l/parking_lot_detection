"""작업 경로의 탐지 뒤 마무리 (D-436). 영상·모델·API 없이 돈다."""

import json

import pytest

from pipeline.vlm.flow_score import finish_scores
from pipeline.vlm.request import TOOL_NAME
from pipeline.vlm.score import ANSWERS_NAME, SCORES_NAME, ScoreRun

# 처리 시간 기록기를 연 채로 돌린다 (D-449)
pytestmark = pytest.mark.usefixtures("timing_lines")

CLIPS = [(12.0, 22.0), (30.0, 40.0)]


def _response(score: int) -> dict:
    arguments = json.dumps({"reason": "근거", "score": score})
    message = {"tool_calls": [{"function": {"name": TOOL_NAME, "arguments": arguments}}]}
    return {"choices": [{"message": message}]}


def test_훅이_오류보다_먼저_불리고_성공한_후보의_답은_남는다(tmp_path, timing_lines):
    events = []

    def send(request: dict) -> dict:
        if request["number"] == 2:
            raise TimeoutError("둘째 후보에서 API가 답하지 않는다")
        return _response(7)

    run = ScoreRun(send, str(tmp_path))
    for number, (start, end) in enumerate(CLIPS, start=1):
        run.submit(number, start, end, 1, lambda number=number: {"number": number}, "held")

    with pytest.raises(TimeoutError):
        finish_scores(run, CLIPS, str(tmp_path), lambda: events.append("detected"))

    # 오류가 올라왔을 때 on_detected는 이미 한 번 불려 있다
    assert events == ["detected"]
    answers = [json.loads(line) for line in (tmp_path / ANSWERS_NAME).read_text().splitlines()]
    assert [(a["start_sec"], a["end_sec"], a["vlm_score"]) for a in answers] == [(12.0, 22.0, 7)]
    # 점수 파일은 쓰지 않는다 (D-344 다-4)
    assert not (tmp_path / SCORES_NAME).exists()
    # 처리 시간 기록: 요청 만들기 줄에 꺼낸 경로가 붙고, 모으기는 오류로 끝나도 한 줄 남는다 (D-449)
    lines = timing_lines()
    assert [line["path"] for line in lines if line["name"] == "vlm.request"] == ["held", "held"]
    assert sum(line["name"] == "vlm.collect" for line in lines) == 1
