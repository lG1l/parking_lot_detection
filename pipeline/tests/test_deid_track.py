"""8단계 틈 메우기 (D-350, D-440). 영상·모델·저자 코드 없이 돈다."""

import json

from pipeline.deidentify.track import (
    faceless_people,
    held_boxes,
    load_person_tracks,
    load_rows,
    person_boxes_at,
    split_runs,
    to_det,
    tracker_detections,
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


def test_frame_not_detected_goes_to_tracker_as_no_boxes(tmp_path):
    plate = {"cls": "plate", "bbox": [800, 450, 860, 470], "conf": 0.5}
    lines = [{"t": 1.0, "dets": [plate]}, {"t": 1.0333, "dets": None}, {"t": 1.0667, "dets": []}]
    path = tmp_path / "deid_boxes.jsonl"
    path.write_text("".join(json.dumps(line) + "\n" for line in lines))

    rows = load_rows(str(path))

    # 탐지하지 않은 줄(None)과 탐지했는데 없던 줄([])이 구분되어 남는다
    assert rows == [(1.0, [plate]), (1.0333, None), (1.0667, [])]
    # 추적기에는 둘 다 박스 없음으로, 프레임 순서를 그대로 넣는다
    assert tracker_detections(rows) == {0: [(1, 0.5, [800, 450, 860, 470])], 1: [], 2: []}


PLATE_BOX = [800, 450, 860, 470]


def _run(length, detected):
    """프레임 length장의 묶음. detected는 {탐지한 프레임 순서: 박스 목록}이고 나머지는 탐지하지 않았다."""
    return [(i / FPS, detected.get(i)) for i in range(length)]


def _plate(kind="detected", box=PLATE_BOX):
    return {"cls": "plate", "bbox": box, "kind": kind}


def _held_frames(held):
    """박스를 둔 프레임 순서 → 그 프레임에 둔 박스들."""
    return {i: [det["bbox"] for det in dets] for i, dets in enumerate(held) if dets}


def test_box_detected_once_is_held_on_frames_around_it():
    # 탐지한 프레임은 0·3·6·9이고 프레임 3에서만 번호판이 잡혔다. 추적기 결과도 프레임 3에만 있다
    run = _run(10, {0: [], 3: [{"cls": "plate", "bbox": PLATE_BOX, "conf": 0.5}], 6: [], 9: []})
    masked = [[_plate()] if i == 3 else [] for i in range(10)]

    held = held_boxes(run, masked)

    # 앞·뒤 사이 프레임에만 둔다. 탐지한 프레임(0·3·6)과 그 너머(7·8)에는 두지 않는다
    assert _held_frames(held) == {i: [PLATE_BOX] for i in (1, 2, 4, 5)}
    assert held[1] == [_plate("held")]


def test_box_is_held_only_where_tracker_left_frames_empty():
    det = {"cls": "plate", "bbox": PLATE_BOX, "conf": 0.5}

    # 짧은 트랙의 끝: 0·3에서 잡혀 1·2는 보간됐고, 4·5는 연장 자격이 없어 비었다
    run = _run(10, {0: [det], 3: [det], 6: [], 9: []})
    masked = [[_plate()] if i in (0, 3) else [] for i in range(10)]
    masked[1] = masked[2] = [_plate("interpolated")]
    assert _held_frames(held_boxes(run, masked)) == {4: [PLATE_BOX], 5: [PLATE_BOX]}

    # 묶음의 끝: 묶음이 프레임 8에서 끝난다. 3·6에서 잡혀 4·5는 보간됐고 7·8이 비었다
    run = _run(9, {0: [], 3: [det], 6: [det]})
    masked = [[_plate()] if i in (3, 6) else [] for i in range(9)]
    masked[4] = masked[5] = [_plate("interpolated")]
    held = _held_frames(held_boxes(run, masked))
    assert held[7] == held[8] == [PLATE_BOX]  # 묶음 안에서만 둔다
    assert 4 not in held and 5 not in held

    # 종류가 다름: 프레임 4의 같은 자리에 얼굴 박스가 있어도 번호판은 덮이지 않았다
    run = _run(10, {0: [], 3: [det], 6: [], 9: []})
    masked = [[] for _ in range(10)]
    masked[3] = [_plate()]
    masked[4] = [{"cls": "face", "bbox": PLATE_BOX, "kind": "extrapolated"}]
    assert _held_frames(held_boxes(run, masked))[4] == [PLATE_BOX]
