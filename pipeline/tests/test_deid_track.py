"""8단계 틈 메우기 (D-350). 영상·모델·저자 코드 없이 돈다."""

import json

from pipeline.deidentify.track import (
    faceless_people,
    load_person_tracks,
    person_boxes_at,
    split_runs,
    to_det,
)

FPS = 30.0


def test_runs_split_where_frames_are_missing():
    rows = [(0.0, []), (1 / FPS, []), (2 / FPS, []), (10.0, []), (10.0 + 1 / FPS, [])]

    runs = split_runs(rows, FPS)

    assert [len(run) for run in runs] == [3, 2]


def test_box_is_cut_to_frame_and_rounded():
    size = (1920, 1080)

    assert to_det("plate", [-5.4, 10.6, 30.2, 40.4], "interpolated", size) == {
        "cls": "plate",
        "bbox": [0, 11, 30, 40],
        "kind": "interpolated",
    }
    assert to_det("plate", [1930.0, 10.0, 1950.0, 40.0], "interpolated", size) is None


def test_only_person_lines_are_read_per_track(tmp_path):
    lines = [
        # 줄 순서는 시간순이 아닐 수 있다
        {"t": 1.1, "track_id": 1, "cls": "person", "bbox": [10, 0, 30, 60], "conf": 0.8},
        {"t": 1.0, "track_id": 1, "cls": "person", "bbox": [0, 0, 20, 60], "conf": 0.8},
        # 차 트랙에 섞인 사람 줄도 읽는다
        {"t": 1.0, "track_id": 2, "cls": "car", "bbox": [100, 100, 300, 200], "conf": 0.9},
        {"t": 1.1, "track_id": 2, "cls": "car", "bbox": [100, 100, 300, 200], "conf": 0.9},
        {"t": 1.2, "track_id": 2, "cls": "person", "bbox": [280, 90, 310, 190], "conf": 0.4},
        {"t": 1.0, "track_id": 3, "bbox": [5, 5, 9, 9]},  # 채널 B 줄은 cls가 없다
    ]
    path = tmp_path / "tracks.jsonl"
    path.write_text("".join(json.dumps(line) + "\n" for line in lines))

    assert load_person_tracks(str(path)) == [
        [(1.0, [0, 0, 20, 60]), (1.1, [10, 0, 30, 60])],
        [(1.2, [280, 90, 310, 190])],
    ]


def test_person_box_is_joined_between_analysis_frames():
    tracks = [[(1.0, [0, 0, 20, 60]), (1.1, [10, 0, 30, 60]), (2.0, [100, 0, 120, 60])]]

    assert person_boxes_at(tracks, 1.0) == [[0, 0, 20, 60]]
    assert person_boxes_at(tracks, 1.05) == [[5.0, 0.0, 25.0, 60.0]]
    assert person_boxes_at(tracks, 0.95) == []  # 트랙이 시작하기 전
    assert person_boxes_at(tracks, 1.5) == []  # 앞·뒤 박스가 0.9초 떨어져 잇지 않는다
    assert person_boxes_at(tracks, 2.05) == []  # 트랙이 끝난 뒤


def test_person_is_covered_whole_only_while_no_face_box_is_inside():
    people = [[0, 0, 40, 100], [200, 0, 240, 100]]
    face = {"cls": "face", "bbox": [10, 5, 30, 25], "kind": "interpolated"}  # 첫 사람 안
    plate = {"cls": "plate", "bbox": [205, 50, 235, 60], "kind": "detected"}  # 둘째 사람 안

    assert faceless_people(people, []) == people
    # 보간으로 이어진 얼굴 박스도 가려진 것으로 본다. 번호판 박스는 얼굴로 치지 않는다
    assert faceless_people(people, [face, plate]) == [[200, 0, 240, 100]]
