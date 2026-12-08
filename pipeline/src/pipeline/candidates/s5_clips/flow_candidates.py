"""영상을 보는 도중에 트랙을 판정하고 후보를 확정한다 (06장 6.5 "확정 시점", D-430).

detect가 줄을 쓰는 대로 받아(LineWatcher) 메모리에 두고, ClipConfirmer가 "지금 해도 된다"고
알려 주는 트랙과 클립만 판정한다. 판정 함수는 파일을 읽어 판정하는 길(run_track_filter,
run_candidate_list)이 쓰는 것을 그대로 부른다. 결과 파일도 같은 이름·같은 내용으로 쓴다.
"""

import json
import shutil
from pathlib import Path
from typing import Protocol

from pipeline.candidates.s1_base.inputs import AnalysisInput, load_input
from pipeline.candidates.s1_base.preview import video_size
from pipeline.candidates.s1_base.roi import build_roi, camera_side_edges
from pipeline.candidates.s3_tracks.car_region import Polygon, draw_region
from pipeline.candidates.s3_tracks.track_preview import make_track_preview
from pipeline.candidates.s4_filter import track_filter
from pipeline.candidates.s4_filter.floor_map import build_floor_map, is_trusted, trust_range
from pipeline.candidates.s4_filter.track_filter import (
    EXCLUDED_FILE,
    RANGES_FILE,
    TRACKS_FILE,
    Scene,
    _write_jsonl,
    judge,
    track_class,
    track_frames,
)
from pipeline.candidates.s5_clips import candidate_list
from pipeline.candidates.s5_clips.candidate_clips import Range, track_ranges
from pipeline.candidates.s5_clips.candidate_list import (
    CANDIDATES_FILE,
    TrackReport,
    candidate_line,
    measure_track,
    track_range_times,
)
from pipeline.candidates.s5_clips.confirm_time import ClipConfirmer, ConfirmedClip
from pipeline.candidates.s5_clips.likely_moment import Damage, build_damage

CONFIRM_LOG_FILE = "confirm_log.jsonl"

# 트랙 파일의 t와 YOLO 구간 파일의 시각 자릿수. 메모리의 시각도 이 자릿수로 맞춰야 파일을 읽은 값과 같다
TIME_DIGITS = 3


class ClipWatcher(Protocol):
    """후보가 확정되는 대로 받아 가는 쪽 (D-435). VLM에 넣을 프레임을 꺼내는 데 쓴다."""

    def on_candidate(self, line: dict) -> None:
        """후보 하나가 확정됐다. line은 후보 목록 파일의 그 줄을 읽은 것과 같다 (04장 4.8)."""

    def on_keep_from(self, time_sec: float) -> None:
        """앞으로 확정될 후보는 이 시각보다 앞의 프레임을 쓰지 않는다. 프레임마다 알린다."""


class FlowJudge:
    """detect의 알림을 받아 트랙 판정과 후보 확정을 그때그때 한다. 영상 하나에 하나 만든다."""

    def __init__(
        self,
        scene: Scene,
        damage: Damage,
        crop_area: int,
        clip_watcher: ClipWatcher | None = None,
    ) -> None:
        # scene.regions는 비어 있는 채로 받아, 구간이 열리고 늘어나는 대로 여기서 채운다
        self.scene = scene
        self.damage = damage
        self.crop_area = crop_area
        self.clip_watcher = clip_watcher
        self.confirmer = ClipConfirmer()
        self.by_time: dict[float, list[dict]] = {}
        self.tracks: dict[int, list[dict]] = {}
        self.filter_report: dict[int, dict] = {}  # 트랙 번호 → filter_report.jsonl의 한 줄
        self.ranges_by_track: dict[int, list[Range]] = {}  # 남은 트랙의 후보 구간
        self.confirmed: list[tuple[ConfirmedClip, list[TrackReport]]] = []
        self._regions: list = []  # YOLO 구간마다의 기준 영역 그림. 내 차를 못 찾은 구간은 None
        self._new_lines: list[tuple[int, float]] = []  # 이번 프레임에 받은 줄의 (트랙 번호, 시각)

    def on_range(self, polygons: list[Polygon]) -> None:
        crop = self.scene.roi.crop
        shape = (crop.reduced_size[1], crop.reduced_size[0])
        # 파일을 읽는 길(_load_regions)은 JSON으로 쓴 좌표로 그린다. 같은 값이 되게 한 번 거친다
        polygons = json.loads(json.dumps(polygons))
        self._regions.append(draw_region(polygons, shape) if polygons else None)

    def on_lines(self, texts: list[str]) -> None:
        for text in texts:
            line = json.loads(text)
            self.by_time.setdefault(line["t"], []).append(line)
            self.tracks.setdefault(line["track_id"], []).append(line)
            self._new_lines.append((line["track_id"], line["t"]))

    def on_frame(self, time_sec: float, run_times: list[float], new_range: bool) -> None:
        self.confirmer.step(
            round(time_sec, TIME_DIGITS),
            [round(t, TIME_DIGITS) for t in run_times],
            new_range,
            self._new_lines,
        )
        self._new_lines = []
        # 마지막 구간의 끝은 YOLO가 도는 동안 계속 늘어난다. 판정은 끝이 정해진 구간만 읽는다
        self.scene.regions[:] = [
            (start, end, region)
            for (start, end), region in zip(self.confirmer.ranges, self._regions, strict=True)
        ]
        self._drain()

    def finish(self, duration_sec: float) -> None:
        self.confirmer.finish(round(duration_sec, TIME_DIGITS))
        self._drain()

    def _drain(self) -> None:
        """지금 판정해도 되는 트랙을 판정하고, 확정된 클립의 유력 시점을 잡는다."""
        for track_id in self.confirmer.due_tracks():
            self.confirmer.set_judged(track_id, self._judge_track(track_id))
        for confirmed in self.confirmer.due_clips():
            reports = self._measure_clip(confirmed)
            self.confirmed.append((confirmed, reports))
            if self.clip_watcher is not None:
                # 후보 목록 파일을 읽은 것과 같은 값이 되게 JSON으로 한 번 거친다
                line = json.loads(json.dumps(candidate_line(confirmed.clip, reports)))
                self.clip_watcher.on_candidate(line)
        # 확정된 후보를 넘긴 뒤에 알린다. 먼저 알리면 방금 확정된 후보의 프레임이 버려진다
        if self.clip_watcher is not None:
            self.clip_watcher.on_keep_from(self.confirmer.keep_from_sec())

    def _judge_track(self, track_id: int) -> list[Range]:
        """트랙 하나를 빼기 규칙으로 판정하고 후보 구간을 돌려준다. 빠진 트랙은 빈 목록이다."""
        lines = self.tracks[track_id]
        cls = track_class([line.get("cls") for line in lines])
        frames = track_frames(lines, cls, self.by_time, self.scene)
        rules, kept_by = judge(lines, cls, frames, self.scene)
        self.filter_report[track_id] = track_filter.report_line(
            track_id, cls, frames, rules, kept_by
        )
        if rules:
            return []
        ranges = track_ranges(
            track_range_times(lines, frames, self.crop_area, self.by_time, self.scene)
        )
        if ranges:
            self.ranges_by_track[track_id] = ranges
        return ranges

    def _measure_clip(self, confirmed: ConfirmedClip) -> list[TrackReport]:
        # 바닥 지도를 믿지 않는 입력은 유력 시점을 만들지 않는다 (run_candidate_list와 같다)
        if not self.scene.trusted:
            return []
        return [
            measure_track(
                i,
                self.tracks[i],
                self.ranges_by_track[i],
                confirmed.clip,
                self.by_time,
                self.scene,
                self.damage,
            )
            for i in confirmed.clip.track_ids
        ]


def new_flow_judge(
    data: AnalysisInput, frame: tuple[int, int], clip_watcher: ClipWatcher | None = None
) -> FlowJudge:
    """입력 하나로 FlowJudge를 만든다. frame은 원본 영상의 (너비, 높이)다."""
    roi = build_roi(data, frame)
    near_edges = camera_side_edges(data.floor_corners)
    scene = Scene(
        roi,
        build_floor_map(data.floor_corners, data.front_edge),
        data.damage_edges,
        [e for e in range(len(data.floor_corners)) if e not in near_edges],
        [],
        is_trusted(trust_range(data.floor_corners, data.front_edge, data.damage_edges)),
    )
    width, height = roi.crop.reduced_size
    damage = build_damage(data, scene.floor_map, scene.far_edges)
    return FlowJudge(scene, damage, width * height, clip_watcher)


def confirm_line(number: int, confirmed: ConfirmedClip) -> dict:
    """confirm_log.jsonl의 한 줄. 후보가 영상의 어느 시각에 확정됐는지 적는다 (개발 확인용)."""
    return {
        "number": number,
        "end_sec": confirmed.clip.end_sec,
        "confirmed_sec": confirmed.confirmed_sec,
        "reason": confirmed.reason,
    }


def write_results(flow: FlowJudge, tracks_dir: str, filter_dir: str, candidates_dir: str) -> None:
    """판정 결과를 run_track_filter·run_candidate_list와 같은 파일로 쓰고, 확정 기록을 더 쓴다."""
    out = Path(filter_dir)
    out.mkdir(parents=True, exist_ok=True)
    for name in (TRACKS_FILE, RANGES_FILE):
        shutil.copyfile(Path(tracks_dir) / name, out / name)
    report = [line for _, line in sorted(flow.filter_report.items())]
    _write_jsonl(out / track_filter.REPORT_FILE, report)
    excluded = [
        {"track_id": line["track_id"], "rules": line["rules"]} for line in report if line["rules"]
    ]
    _write_jsonl(out / EXCLUDED_FILE, excluded)

    out = Path(candidates_dir)
    out.mkdir(parents=True, exist_ok=True)
    _write_jsonl(
        out / CANDIDATES_FILE, [candidate_line(c.clip, reports) for c, reports in flow.confirmed]
    )
    _write_jsonl(
        out / candidate_list.REPORT_FILE,
        [
            candidate_list.report_line(n, report)
            for n, (_, reports) in enumerate(flow.confirmed, 1)
            for report in reports
        ],
    )
    _write_jsonl(
        out / CONFIRM_LOG_FILE, [confirm_line(n, c) for n, (c, _) in enumerate(flow.confirmed, 1)]
    )
    print(f"트랙 {len(report)} · 남음 {len(report) - len(excluded)} · 후보 {len(flow.confirmed)}개")


def run_flow_detection(
    video_path: str,
    input_path: str,
    weights_path: str,
    tracks_dir: str,
    filter_dir: str,
    candidates_dir: str,
) -> None:
    """영상을 한 번 읽으며 트랙 파일을 쓰고, 그 도중에 트랙을 빼고 후보를 확정한다."""
    frame = video_size(video_path)
    flow = new_flow_judge(load_input(input_path, *frame), frame)
    make_track_preview(
        video_path, input_path, weights_path, tracks_dir, None, make_video=False, watcher=flow
    )
    write_results(flow, tracks_dir, filter_dir, candidates_dir)
