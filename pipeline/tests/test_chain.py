"""명령 잇기(10-가, D-359)의 상위 후보 고르기와 부르는 순서. 영상·모델·API 없이 돈다."""

import json
import os

import pytest

from pipeline import chain
from pipeline.vlm.call import CallError

# 처리 시간 기록기를 연 채로 돌린다 (D-449)
pytestmark = pytest.mark.usefixtures("timing_lines")

# chain이 부르는 순서대로의 실행 함수 다섯 개. 후보 탐지와 VLM 점수는 작업 경로 하나가 됐다 (D-436)
STEP_NAMES = [
    "run_still",
    "run_flow_analysis",
    "run_detect",
    "run_track",
    "run_mask",
]


def _row(list_kind, rank, score=None):
    return {"list_kind": list_kind, "rank": rank, "vlm_score": score}


# 후보 1~5 (줄 순서 = 후보 번호)
FIVE_ROWS = [
    _row("main", 2, 40),
    _row("parse_failed", 1),
    _row("main", 1, 85),
    _row("main", 3, 10),
    _row("parse_failed", 2),
]


def test_pick_top_two_of_each_list():
    # 후보군 목록의 3·1, 파싱 실패 목록의 2·5. 후보 4는 3위라 빠진다
    assert chain.pick_top_candidates(FIVE_ROWS, 2) == [1, 2, 3, 5]


def test_pick_top_one_of_each_list_and_empty():
    assert chain.pick_top_candidates(FIVE_ROWS, 1) == [2, 3]
    assert chain.pick_top_candidates([], 2) == []


@pytest.fixture
def fake_steps(monkeypatch):
    """다섯 실행 함수를 부른 이름과 인자만 적는 가짜로 바꾼다. 적은 목록을 준다.

    이름 붙여 준 인자는 calls.kwargs에 함수 이름별로 적는다.
    """

    class Calls(list):
        kwargs: dict

    calls = Calls()
    calls.kwargs = {}
    for name in STEP_NAMES:

        def fake(*args, _name=name, **kwargs):
            calls.append((_name, args))
            calls.kwargs[_name] = kwargs

        monkeypatch.setattr(chain, name, fake)
    return calls


def _fake_analysis(monkeypatch, calls, rows=None, error=None):
    """run_flow_analysis만 점수 파일을 쓰거나(rows) 오류를 내는(error) 가짜로 다시 바꾼다."""

    def fake(*args, yolo=None):
        scores_dir, on_answer, use_saved, on_detected = args[6:]
        calls.kwargs["run_flow_analysis"] = {"yolo": yolo}
        # 한 번에 도는 명령은 훅이 없고 저장된 답을 쓰지 않는다 (D-363 라-12)
        assert on_answer is None and use_saved is False and on_detected is None
        calls.append(("run_flow_analysis", args[:7]))
        if error:
            raise error
        os.makedirs(scores_dir)
        with open(os.path.join(scores_dir, chain.SCORES_NAME), "w") as f:
            f.writelines(json.dumps(row) + "\n" for row in rows)

    monkeypatch.setattr(chain, "run_flow_analysis", fake)


def _run(tmp_path):
    return chain.main(["v.mp4", "in.json", "yolo.pt", "models", str(tmp_path)])


def test_calls_five_steps_in_order(tmp_path, monkeypatch, fake_steps):
    _fake_analysis(monkeypatch, fake_steps, rows=[_row("main", 2, 10), _row("main", 1, 30)])
    assert _run(tmp_path) == 0
    assert [name for name, _ in fake_steps] == STEP_NAMES
    args = dict(fake_steps)
    # 탐지와 가리기가 같은 후보 번호 글을 받는다
    assert args["run_detect"][-1] == "1,2"
    assert args["run_mask"][-1] == "1,2"
    # 작업 경로는 단계별 폴더 넷을 받는다. 확인용 영상을 만드는 인자는 없다 (D-425)
    out = str(tmp_path)
    assert args["run_flow_analysis"] == (
        "v.mp4",
        "in.json",
        "yolo.pt",
        os.path.join(out, chain.DIR_TRACKS),
        os.path.join(out, chain.DIR_FILTER),
        os.path.join(out, chain.DIR_CANDIDATES),
        os.path.join(out, chain.DIR_SCORES),
    )


def test_no_candidates_ends_normally_without_masking(tmp_path, monkeypatch, fake_steps):
    _fake_analysis(monkeypatch, fake_steps, rows=[])
    assert _run(tmp_path) == 0
    assert [name for name, _ in fake_steps] == STEP_NAMES[:2]


def test_score_error_stops_chain(tmp_path, monkeypatch, fake_steps):
    _fake_analysis(monkeypatch, fake_steps, error=CallError("OPENAI_API_KEY가 없다"))
    assert _run(tmp_path) == 1
    assert [name for name, _ in fake_steps] == STEP_NAMES[:2]


def test_masking_job_turns_off_preview_video(tmp_path, fake_steps, timing_lines):
    # 작업 경로는 확인용 영상 cNN_boxes.mp4를 만들지 않는다 (D-438)
    chain.run_masking_job("v.mp4", "in.json", "models", str(tmp_path), [1, 2])
    assert fake_steps.kwargs["run_detect"] == {"write_preview": False, "detector": None}
    # 처리 시간 기록: 비식별화 세 구간이 차례로 한 줄씩이다 (D-449)
    names = [line["name"] for line in timing_lines()]
    assert names == ["deid.detect", "deid.track", "deid.mask"]


def test_jobs_pass_given_models_to_steps(tmp_path, monkeypatch, fake_steps):
    # 워커가 연 모델을 그대로 넘긴다. 정지 장면과 채널 A는 YOLO를 따로 쓴다 (D-445)
    _fake_analysis(monkeypatch, fake_steps, rows=[])
    models = chain.Models("still-yolo", "track-yolo", "detector")
    chain.run_still_job("v.mp4", "yolo.pt", "models", str(tmp_path), models)
    chain.run_analysis_job("v.mp4", "in.json", "yolo.pt", str(tmp_path), models=models)
    chain.run_masking_job("v.mp4", "in.json", "models", str(tmp_path), [1], models)
    assert fake_steps.kwargs["run_still"] == {"yolo": "still-yolo", "detector": "detector"}
    assert fake_steps.kwargs["run_flow_analysis"] == {"yolo": "track-yolo"}
    assert fake_steps.kwargs["run_detect"] == {"write_preview": False, "detector": "detector"}


def test_open_models_opens_two_yolos_and_one_detector(monkeypatch):
    opened = []
    monkeypatch.setattr(chain, "check_model_dir", lambda model_dir: None)
    monkeypatch.setattr(
        chain, "load_detector", lambda model_dir: (opened.append("detector") or "d", "cpu")
    )
    monkeypatch.setattr(chain, "open_yolo", lambda path: opened.append("yolo") or object())
    models = chain.open_models("yolo.pt", "models")
    assert opened == ["detector", "yolo", "yolo"]
    assert models.detector == "d" and models.still_yolo is not models.track_yolo
