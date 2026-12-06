from types import SimpleNamespace

import numpy as np
import pytest
import supervision as sv

from pipeline.candidates.s1_base.crop import Crop
from pipeline.candidates.s3_tracks import channel_a
from pipeline.candidates.s3_tracks.channel_a import track_lines

# 원본 1280×720 영역을 640×360으로 줄인 분석 크롭. 줄인 좌표 × 2 + (400, 200) = 원본 좌표
CROP = Crop((400, 200, 1680, 920), (640, 360))
NAMES = {0: "person", 2: "car"}


def test_확정된_트랙만_원본_좌표_정수_bbox로_줄이_된다():
    tracked = sv.Detections(
        xyxy=np.array([[100.0, 50.0, 200.0, 150.0], [300.2, 100.4, 400.6, 160.8]]),
        confidence=np.array([0.9, 0.774]),
        class_id=np.array([2, 0]),
        # 첫 사각형은 아직 확정되지 않았다. 둘째는 추적기 번호 6이다
        tracker_id=np.array([-1, 6]),
    )

    lines = track_lines(tracked, NAMES, 43.70949, CROP)

    assert lines == [
        {
            "t": 43.709,
            "track_id": 6,
            "cls": "person",
            # (300.2, 100.4, 400.6, 160.8) × 2 + (400, 200) = (1000.4, 400.8, 1201.2, 521.6)
            "bbox": [1000, 401, 1201, 522],
            "conf": 0.77,
        }
    ]
    assert all(type(v) is int for v in lines[0]["bbox"])
    assert type(lines[0]["track_id"]) is int


def test_open_channel_a_uses_given_model_without_opening(monkeypatch, tmp_path):
    # 워커가 연 모델을 받으면 가중치 파일을 보지도 열지도 않고, 추적기만 새로 만든다 (D-445)
    monkeypatch.setattr(channel_a, "YOLO", lambda path: pytest.fail("모델을 다시 열면 안 된다"))
    model = SimpleNamespace(names=dict(enumerate(channel_a.CLASS_NAMES)))
    first = channel_a.open_channel_a(tmp_path / "none.pt", model)
    second = channel_a.open_channel_a(tmp_path / "none.pt", model)
    assert first.model is model and second.model is model
    assert first.tracker is not second.tracker
