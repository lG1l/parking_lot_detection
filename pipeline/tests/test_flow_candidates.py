"""영상을 보는 도중에 판정한 결과가 파일을 다 쓴 뒤 읽어 판정한 결과와 같은지 본다 (D-430).

영상과 모델 없이, detect가 하는 것과 같은 순서로 줄·구간·프레임을 흘려 넣는다.
같은 줄을 트랙 파일로도 써 두고 run_track_filter → run_candidate_list를 돌려 결과 파일을 견준다.
"""

import json
from pathlib import Path

import pytest

from pipeline.candidates.s1_base.inputs import load_input
from pipeline.candidates.s1_base.video import SAMPLING_FPS
from pipeline.candidates.s2_motion.channel_b import MOG2_STABLE_SEC
from pipeline.candidates.s3_tracks.track_preview import DetectResult, _write_lines, write_ranges
from pipeline.candidates.s3_tracks.yolo_switch import YOLO_AFTER_SEC, YOLO_BEFORE_SEC, YoloSwitch
from pipeline.candidates.s4_filter import track_filter
from pipeline.candidates.s4_filter.track_filter import (
    EXCLUDED_FILE,
    RANGES_FILE,
    TRACKS_FILE,
    run_track_filter,
)
from pipeline.candidates.s5_clips import candidate_list, flow_candidates
from pipeline.candidates.s5_clips.candidate_list import CANDIDATES_FILE, run_candidate_list
from pipeline.candidates.s5_clips.confirm_time import REASON_EOF
from pipeline.candidates.s5_clips.flow_candidates import (
    CONFIRM_LOG_FILE,
    new_flow_judge,
    run_flow_detection,
    write_results,
)

FRAME_SIZE = (1920, 1080)
# 실제 프레임 시각은 0.1초의 배수가 아니다. 반올림이 어긋나면 드러나도록 조금 밀어 둔다
TIME_OFFSET = 0.0093
BASE = MOG2_STABLE_SEC + YOLO_BEFORE_SEC + 20
END_SEC = BASE + 110

VEHICLE = {"det_id": 5, "bbox": [715, 452, 1259, 729]}
CORNERS = [[732, 723], [956, 743], [1273, 641], [1027, 638]]
# 넷째 모서리를 옮겨 거리를 계산할 수 없게 한 네모. 바닥 지도를 믿지 않는 입력이 된다
BAD_CORNERS = [[732, 723], [956, 743], [1273, 641], [1027, 700]]

# 구간마다 번갈아 쓰는 기준 영역 (줄인 프레임 좌표). 빈 목록은 내 차를 찾지 못한 구간이다
CAR_REGIONS = [[[[120, 110], [390, 110], [390, 245], [120, 245]]], []]

MOVED_PX = 5000  # 움직인 프레임으로 치는 넓이보다 충분히 크다

# ROI 움직임이 있는 (시작, 끝). 둘째는 첫 구간이 끝나고 0.3초 뒤에 새 구간이 시작하게 맞췄다
ON_AGAIN = BASE + 20 + YOLO_AFTER_SEC + YOLO_BEFORE_SEC + 3 / SAMPLING_FPS
# 마지막은 영상이 끝날 때까지 이어진다
MOTION = [
    (BASE, BASE + 20),
    (ON_AGAIN, ON_AGAIN + 15),
    (BASE + 80, BASE + 82),
    (END_SEC - 5, END_SEC),
]

# 채널 A 트랙: 번호 → (시작, 끝, 클래스, 시작 bbox, 1초에 움직이는 px, moved_px)
TRACKS = {
    # 파손 변 옆을 지나가는 사람
    1: (BASE + 2, BASE + 12, "person", [1400, 480, 1460, 700], -25, MOVED_PX),
    # ROI에 닿지 않는 먼 차. 빠진다
    2: (BASE + 1, BASE + 15, "car", [480, 240, 560, 290], 2, MOVED_PX),
    # 첫 구간의 끝에서 다음 구간으로 이어지는 사람
    3: (BASE + 18, ON_AGAIN + 10, "person", [1300, 500, 1360, 720], -4, MOVED_PX),
    # 움직임이 없는 차. 남지만 후보 구간이 없다. 켜지기 전부터 있어서 앞쪽 줄은 거슬러 돌려 나온다
    4: (BASE - 6, BASE + 9, "car", [1300, 600, 1500, 700], 0, 0),
    # 한참 뒤에 잠깐 지나가는 사람. 따로 떨어진 후보가 된다
    5: (BASE + 80, BASE + 83, "person", [1350, 480, 1410, 700], -30, MOVED_PX),
    # 영상이 끝날 때까지 남아 있는 사람. 영상 끝에서 확정된다
    6: (END_SEC - 4, END_SEC, "person", [1400, 480, 1460, 700], -20, MOVED_PX),
}
# 채널 B 트랙: YOLO가 꺼진 프레임에도 줄이 나온다. 뒤에 거슬러 돌린 채널 A 줄과 시각이 겹친다
BLOBS = {
    1001: (BASE - YOLO_BEFORE_SEC, BASE + 4, None, [1250, 600, 1300, 660], -10, MOVED_PX),
}


def _in(t, spans):
    return any(start - 1e-6 <= t <= end + 1e-6 for start, end in spans)


def _lines(tracks, t):
    """시각 t에 나오는 트랙 줄. detect처럼 t를 소수 셋째 자리로 적는다."""
    lines = []
    for track_id, (start, end, cls, bbox, speed, moved_px) in tracks.items():
        if not start - 1e-6 <= t <= end + 1e-6:
            continue
        shift = round(speed * (t - start))
        moved = [bbox[0] + shift, bbox[1], bbox[2] + shift, bbox[3]]
        lines.append(
            {
                "t": round(t, 3),
                "track_id": track_id,
                "cls": cls,
                "bbox": moved,
                "conf": 0.8,
                "moved_px": moved_px,
            }
        )
    return lines


def _play(watcher, tracks_dir):
    """진짜 YoloSwitch로 켜고 끄며 detect와 같은 순서로 알리고, 같은 줄을 트랙 파일로 쓴다."""
    switch = YoloSwitch()
    result = DetectResult(switch.ranges)
    tracks_dir.mkdir()
    with open(tracks_dir / TRACKS_FILE, "w", encoding="utf-8") as f:
        for index in range(round(END_SEC * SAMPLING_FPS)):
            t = index / SAMPLING_FPS + TIME_OFFSET
            opened = len(switch.ranges)
            decision = switch.step(t, _in(t, MOTION))
            run_times = [*decision.backfill_times, t] if decision.run else []
            new_range = opened < len(switch.ranges)
            if new_range:
                polygons = CAR_REGIONS[opened % len(CAR_REGIONS)]
                result.car_regions.append(polygons)
                result.yolo_frames.append(0)
                watcher.on_range(polygons)
            for run in run_times:
                _write_lines(f, _lines(TRACKS, run), watcher)
            _write_lines(f, _lines(BLOBS, t), watcher)
            result.duration_sec = t
            watcher.on_frame(t, run_times, new_range)
    watcher.finish(result.duration_sec)
    write_ranges(str(tracks_dir / RANGES_FILE), "v.mp4", result)


def _read(path):
    return [json.loads(text) for text in path.read_text(encoding="utf-8").splitlines()]


def _write_input(tmp_path, corners):
    damage = {
        "visible": True,
        "damage_bbox": [864, 592, 1027, 659],
        "floor_corners": corners,
        "front_edge": 0,
        "damage_edges": [1],
    }
    input_path = tmp_path / "in.json"
    input_path.write_text(json.dumps({"vehicle": VEHICLE, "damage": damage}), encoding="utf-8")
    return input_path


def _run_both(tmp_path, monkeypatch, corners):
    """흐름 길과 파일 길을 둘 다 돌리고 (흐름 결과 폴더 둘, 파일 결과 폴더 둘)을 돌려준다."""
    input_path = _write_input(tmp_path, corners)
    # 영상 없이 돌린다. 두 길 모두 영상에서는 크기만 읽는다
    monkeypatch.setattr(track_filter, "video_size", lambda _: FRAME_SIZE)
    monkeypatch.setattr(candidate_list, "video_size", lambda _: FRAME_SIZE)

    monkeypatch.setattr(flow_candidates, "video_size", lambda _: FRAME_SIZE)

    def fake_preview(video, input_path, weights, tracks_dir, drawings, make_video, watcher):
        # 작업 경로는 확인용 영상을 만들지 않는다 (D-425)
        assert drawings is None and make_video is False
        _play(watcher, Path(tracks_dir))

    # detect 대신 합성 줄을 흘린다. 흐름 길의 나머지(입력 읽기 → 판정 → 파일 쓰기)는 진짜다
    monkeypatch.setattr(flow_candidates, "make_track_preview", fake_preview)
    tracks_dir = tmp_path / "tracks"
    dirs = [tmp_path / name for name in ("flow_filter", "flow_clips", "file_filter", "file_clips")]
    run_flow_detection(
        "v.mp4", str(input_path), "yolo.pt", str(tracks_dir), str(dirs[0]), str(dirs[1])
    )
    run_track_filter("v.mp4", str(input_path), str(tracks_dir), str(dirs[2]), make_video=False)
    run_candidate_list("v.mp4", str(input_path), str(dirs[2]), str(dirs[3]), None, False)
    # 흐름 길이 빠뜨린 파일이 없는지 본다. 더 쓰는 것은 확정 기록 하나뿐이다
    names = [sorted(path.name for path in d.iterdir()) for d in dirs]
    assert names[0] == names[2]
    assert names[1] == sorted([*names[3], CONFIRM_LOG_FILE])
    return dirs


def _assert_same_files(flow_dir: Path, file_dir: Path, names):
    for name in names:
        assert (flow_dir / name).read_bytes() == (file_dir / name).read_bytes(), name


FILTER_FILES = (TRACKS_FILE, RANGES_FILE, track_filter.REPORT_FILE, EXCLUDED_FILE)
CLIP_FILES = (CANDIDATES_FILE, candidate_list.REPORT_FILE)


def test_도중에_판정한_결과_파일이_다_쓴_뒤_읽어_판정한_것과_같다(tmp_path, monkeypatch):
    flow_filter, flow_clips, file_filter, file_clips = _run_both(tmp_path, monkeypatch, CORNERS)

    _assert_same_files(flow_filter, file_filter, FILTER_FILES)
    _assert_same_files(flow_clips, file_clips, CLIP_FILES)

    # 견준 것이 빈 파일끼리가 아닌지 본다
    assert [line["track_id"] for line in _read(flow_filter / EXCLUDED_FILE)] == [2]
    candidates = _read(flow_clips / CANDIDATES_FILE)
    assert len(candidates) >= 2
    assert any(line["likely_moments"] for line in candidates)
    # 두 구간에 걸친 트랙도 한 번만 판정돼 후보에 든다
    assert any(3 in line["track_ids"] for line in candidates)
    assert len(json.loads((flow_filter / RANGES_FILE).read_text())["ranges"]) == 5


def test_확정_기록은_후보마다_한_줄이고_영상이_끝나기_전에_확정된_후보가_있다(
    tmp_path, monkeypatch
):
    _, flow_clips, _, _ = _run_both(tmp_path, monkeypatch, CORNERS)
    candidates = _read(flow_clips / CANDIDATES_FILE)
    log = _read(flow_clips / CONFIRM_LOG_FILE)

    assert [line["number"] for line in log] == list(range(1, len(candidates) + 1))
    assert [line["end_sec"] for line in log] == [line["end_sec"] for line in candidates]
    early = [line for line in log if line["reason"] != REASON_EOF]
    assert early
    # 영상 끝까지 이어진 후보만 영상 끝에서 확정된다
    assert [line["reason"] for line in log[len(early) :]] == [REASON_EOF]
    # 확정은 클립이 끝난 뒤, 영상이 끝나기 전이다
    assert all(line["end_sec"] < line["confirmed_sec"] < END_SEC - 1 for line in early)


def test_바닥_지도를_믿지_않는_입력도_두_길의_결과가_같다(tmp_path, monkeypatch):
    flow_filter, flow_clips, file_filter, file_clips = _run_both(tmp_path, monkeypatch, BAD_CORNERS)

    _assert_same_files(flow_filter, file_filter, FILTER_FILES)
    _assert_same_files(flow_clips, file_clips, CLIP_FILES)
    candidates = _read(flow_clips / CANDIDATES_FILE)
    assert candidates
    # 유력 시점은 만들지 않는다
    assert all(line["likely_moments"] == [] for line in candidates)
    assert (flow_clips / candidate_list.REPORT_FILE).read_bytes() == b""


@pytest.mark.parametrize("corners", [CORNERS, BAD_CORNERS])
def test_구간과_기준_영역은_파일에_적힌_것과_같다(tmp_path, monkeypatch, corners):
    input_path = _write_input(tmp_path, corners)
    flow = new_flow_judge(load_input(str(input_path), *FRAME_SIZE), FRAME_SIZE)
    _play(flow, tmp_path / "tracks")

    loaded = track_filter._load_regions(tmp_path / "tracks" / RANGES_FILE, flow.scene.roi.crop)
    assert [(s, e) for s, e, _ in flow.scene.regions] == [(s, e) for s, e, _ in loaded]
    for (_, _, mine), (_, _, theirs) in zip(flow.scene.regions, loaded, strict=True):
        assert (mine is None) == (theirs is None)
        assert mine is None or (mine == theirs).all()


class _Recorder:
    """후보와 하한을 받은 순서대로 적는다."""

    def __init__(self):
        self.candidates = []
        self.keep_from = []  # 후보를 받은 순간까지 알려진 하한 가운데 가장 늦은 것
        self._latest = float("-inf")

    def on_candidate(self, line):
        self.candidates.append(line)
        self.keep_from.append(self._latest)

    def on_keep_from(self, time_sec):
        self._latest = max(self._latest, time_sec)


def test_확정된_후보는_파일의_줄과_같고_하한은_후보_시작보다_앞이다(tmp_path):
    recorder = _Recorder()
    input_path = _write_input(tmp_path, CORNERS)
    flow = new_flow_judge(load_input(str(input_path), *FRAME_SIZE), FRAME_SIZE, recorder)
    _play(flow, tmp_path / "tracks")
    write_results(flow, str(tmp_path / "tracks"), str(tmp_path / "filter"), str(tmp_path / "clips"))

    assert recorder.candidates == _read(tmp_path / "clips" / CANDIDATES_FILE)
    assert recorder.candidates
    for line, keep_from in zip(recorder.candidates, recorder.keep_from, strict=True):
        assert keep_from <= line["start_sec"]
