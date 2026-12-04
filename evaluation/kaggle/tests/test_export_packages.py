"""꾸러미 번호 붙이기와 요청을 꾸러미로 풀기 (영상 파일 없이 돈다)."""

import numpy as np
from export_packages import ANSWER_HEADING, instruction_text, number_packages, unpack_request

from pipeline.candidates.s1_base.inputs import AnalysisInput
from pipeline.vlm.frames import CandidateFrames, VlmFrame
from pipeline.vlm.request import SYSTEM_PROMPT, build_request


def test_number_packages_does_not_depend_on_the_other_keys():
    keys = [("a", 1), ("a", 2), ("b", 1), ("c", 1), ("d", 1)]
    first = number_packages(keys, 7)
    assert len(set(first.values())) == 5
    # 일부만 먼저 내보내도 같은 번호가 나온다
    assert number_packages(keys[:2], 7) == {key: first[key] for key in keys[:2]}
    assert number_packages(keys, 8)[("a", 1)] != first[("a", 1)]


def test_unpack_request_keeps_the_order_of_the_service_request(tmp_path):
    image = np.zeros((40, 60, 3), dtype=np.uint8)
    data = AnalysisInput(
        vehicle_bbox=(10, 10, 50, 30),
        visible=True,
        damage_bbox=(20, 15, 30, 25),
        floor_corners=[(10, 30), (50, 30), (50, 20), (10, 20)],
        front_edge=0,
        damage_edges=[0],
        description="문 쪽이 긁혔다",
    )
    candidate = CandidateFrames(
        1, 3.0, 5.0, guide=image, frames=[VlmFrame(1, 3.0, image), VlmFrame(2, 3.5, image)]
    )
    request = build_request(candidate, data, (0, 0, 60, 40))
    folder = tmp_path / "p0001"

    assert unpack_request(request, folder) == 2
    assert sorted(p.name for p in folder.glob("*.jpg")) == ["f01.jpg", "f02.jpg", "guide.jpg"]
    texts = [p["text"] for p in request["messages"][1]["content"] if p["type"] == "text"]
    guide = (folder / "안내.md").read_text(encoding="utf-8")
    # 안내 글 → 설명 글 → 캡션 2개가 요청과 같은 순서로 들어 있다
    places = [guide.index(text) for text in texts]
    assert len(texts) == 4 and places == sorted(places)
    assert guide.index("[이미지: guide.jpg]") < guide.index("<user_description>")

    prompt = instruction_text(request["messages"][0]["content"])
    cut = SYSTEM_PROMPT.index(ANSWER_HEADING)
    assert prompt[:cut] == SYSTEM_PROMPT[:cut]
    assert "답.json" in prompt[cut:]
