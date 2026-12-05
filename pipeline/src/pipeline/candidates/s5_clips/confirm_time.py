"""후보를 영상을 보는 도중에 확정하는 시점 계산 (06장 6.5 "확정 시점", D-430).

분석 프레임마다 (시각, YOLO를 돌린 프레임 시각, 새 구간 여부, 그 프레임에 나온 줄)만 받아
"지금 판정해도 되는 트랙"과 "지금 확정해도 되는 클립"을 알려 준다.
영상·모델·판정 규칙을 모른다. 숫자 계산뿐이라 영상 없이 테스트한다.

부르는 순서 (프레임 한 장마다):
1. step() — 그 프레임의 줄(거슬러 돌린 줄, 채널 B 줄 포함)을 모두 모아 한 번에 넣는다
2. due_tracks() — 나온 트랙을 판정하고 set_judged()로 결과를 돌려준다
3. due_clips() — 확정된 클립을 받는다
영상이 끝나면 finish()를 부르고 2·3을 한 번 더 한다.
"""

import math
from dataclasses import dataclass

from pipeline.candidates.s1_base.video import SAMPLING_FPS
from pipeline.candidates.s3_tracks.yolo_switch import YOLO_BEFORE_SEC
from pipeline.candidates.s5_clips.candidate_clips import (
    CLIP_MARGIN_SEC,
    CLIP_MAX_SEC,
    CLIP_TIME_DIGITS,
    MERGE_GAP_SEC,
    Clip,
    Range,
    join_overlapping,
    make_clips,
    merge_near,
    split_clips,
)

# 추적기 유지 시간: 마지막 줄 뒤 이 시간 안에 다시 잡히면 같은 트랙으로 이어진다 (06장 규칙 5, D-430).
# 채널 A는 1초 이하 공백만 잇는다. 채널 B는 프레임 수로 세고 짝짓기 뒤에 지워서
# 한 프레임 더 긴 공백까지 잇는다. 두 채널 가운데 긴 쪽을 쓴다
TRACK_KEEP_SEC = 1.0 + 1 / SAMPLING_FPS

# 클립 시각을 0.1초 단위로 반올림하면서 끝이 늦어질 수 있는 만큼의 여유
ROUND_SLACK_SEC = 10**-CLIP_TIME_DIGITS

# confirm_log.jsonl의 reason: 묶음의 한계 시각이 어느 쪽이었는지
REASON_GAP = "gap"  # 묶음 끝 + 후보 구간 합치기 간격
REASON_FULL = "full"  # 묶음의 첫 움직임 + 후보 클립 길이
REASON_EOF = "eof"  # 영상 끝

_TIME_EPS = 1e-6


@dataclass(frozen=True)
class ConfirmedClip:
    """확정된 클립 하나와 확정한 때."""

    clip: Clip
    confirmed_sec: float  # 확정한 순간의 프레임 시각
    reason: str


def limit_time(start: float, end: float) -> tuple[float, str]:
    """묶음 하나의 한계 시각과 그 종류. 이 시각보다 뒤에 시작하는 후보 구간은 이 묶음을 바꾸지 못한다.

    묶음에 붙지도 않고(사이가 합치기 간격을 넘거나 합친 길이가 클립 길이를 넘는다)
    이 묶음의 클립과 겹치지도 않는다 (D-430 "한계 시각이 맞는 이유").
    두 값이 같으면 gap으로 적는다.
    """
    by_gap = end + MERGE_GAP_SEC
    by_length = start + CLIP_MAX_SEC
    if end - start <= CLIP_MAX_SEC + _TIME_EPS and by_length < by_gap - _TIME_EPS:
        return by_length + ROUND_SLACK_SEC, REASON_FULL
    return by_gap + ROUND_SLACK_SEC, REASON_GAP


class ClipConfirmer:
    """영상 하나에 하나 만들고, 분석 프레임을 시간순으로 한 장씩 step()에 넣는다."""

    def __init__(self) -> None:
        # YOLO 구간 (시작, 끝). 돌린 프레임 시각으로 스스로 만든다 (D-428 결정 3)
        self.ranges: list[Range] = []
        self._now = 0.0
        self._on = False
        # 확정선: 앞으로 YOLO가 돌 프레임은 모두 이 시각 이후다.
        # YOLO가 꺼질 때 뒤로 물러나므로 프레임마다 새로 계산한다
        self._line_sec = -math.inf
        self._first: dict[int, float] = {}  # 트랙의 첫 줄 시각
        self._last: dict[int, float] = {}  # 트랙의 마지막 줄 시각
        self._judged: set[int] = set()
        self._kept: dict[int, list[Range]] = {}  # 남은 트랙의 후보 구간
        self._done_bundles = 0  # 확정한 묶음 수. 묶음은 앞에서부터 차례로 확정한다
        self._duration: float | None = None  # 영상 길이. 영상이 끝나야 안다

    def step(
        self,
        time_sec: float,
        run_times: list[float],
        new_range: bool,
        lines: list[tuple[int, float]],
    ) -> None:
        """분석 프레임 한 장을 반영한다.

        run_times는 이 프레임에서 YOLO를 돌린 프레임 시각(거슬러 돌린 것 포함, 시간순)이고
        꺼져 있으면 비어 있다. lines는 이 프레임에서 나온 줄의 (트랙 번호, 줄 시각)이다.
        """
        self._now = time_sec
        self._on = bool(run_times)
        if run_times:
            if new_range or not self.ranges:
                self.ranges.append((run_times[0], run_times[-1]))
            else:
                self.ranges[-1] = (self.ranges[-1][0], run_times[-1])
        for track_id, t in lines:
            self._first.setdefault(track_id, t)
            self._last[track_id] = t
        self._line_sec = time_sec if self._on else time_sec - YOLO_BEFORE_SEC

    def finish(self, duration: float) -> None:
        """영상이 끝났다. 뒤이어 due_tracks()와 due_clips()가 남은 것을 모두 내준다."""
        self._on = False
        self._line_sec = math.inf
        self._duration = duration

    def due_tracks(self) -> list[int]:
        """지금 판정해도 결과가 바뀌지 않는 트랙. set_judged()를 부를 때까지 계속 나온다."""
        return sorted(
            track_id
            for track_id in self._last
            if track_id not in self._judged and self._track_ended(track_id)
        )

    def set_judged(self, track_id: int, ranges: list[Range]) -> None:
        """트랙의 판정 결과를 받는다. ranges는 그 트랙의 후보 구간이고, 빠진 트랙은 빈 목록이다."""
        self._judged.add(track_id)
        if ranges:
            self._kept[track_id] = ranges

    def due_clips(self) -> list[ConfirmedClip]:
        """지금 확정해도 결과가 바뀌지 않는 클립 (시작 순). 한 번 내준 클립은 다시 내주지 않는다."""
        ended = self._duration is not None
        bundles = merge_near(join_overlapping([r for rs in self._kept.values() for r in rs]))
        # 영상 길이는 클립 끝을 자를 때만 쓴다. 도중에 확정하는 클립의 끝은 지금 시각보다 앞이다
        clips = make_clips(self._kept, self._duration if ended else math.inf)
        index = sum(len(split_clips(*bundle)) for bundle in bundles[: self._done_bundles])

        confirmed = []
        for start, end in bundles[self._done_bundles :]:
            limit, reason = limit_time(start, end)
            if not self._line_sec > limit or self._waiting_before(limit):
                break
            count = len(split_clips(start, end))
            confirmed += [
                ConfirmedClip(clip, self._now, REASON_EOF if ended else reason)
                for clip in clips[index : index + count]
            ]
            index += count
            self._done_bundles += 1
        return confirmed

    def keep_from_sec(self) -> float:
        """앞으로 확정될 클립은 이 시각보다 앞의 프레임을 쓰지 않는다 (D-435 "쥐는 범위").

        새 후보 구간이 생길 수 있는 가장 이른 시각은 다음 셋 가운데 가장 이른 것이다:
        확정선(앞으로 나올 줄), 아직 판정하지 않은 트랙의 첫 줄, 아직 확정하지 않은 묶음의 시작.
        클립은 거기서 앞뒤 여유만큼 앞에서 시작하고, 시작을 0.1초로 반올림하면서 그만큼 더 당겨질 수 있다.
        """
        waiting = [first for track_id, first in self._first.items() if track_id not in self._judged]
        bundles = merge_near(join_overlapping([r for rs in self._kept.values() for r in rs]))
        pending = [start for start, _ in bundles[self._done_bundles :]]
        return min([self._line_sec, *waiting, *pending]) - CLIP_MARGIN_SEC - ROUND_SLACK_SEC

    def _range_closed(self) -> bool:
        """마지막 YOLO 구간의 끝이 정해졌는지. 꺼진 뒤에도 확정선이 끝을 넘기 전에는 같은 구간이 늘어날 수 있다."""
        return not self._on and self._line_sec > self.ranges[-1][1]

    def _track_ended(self, track_id: int) -> bool:
        """트랙에 줄이 더 붙지 않고, 트랙이 든 구간의 끝도 정해졌는지."""
        last = self._last[track_id]
        if not self._line_sec > last + TRACK_KEEP_SEC:
            return False
        if not self.ranges:
            return True
        # 끝이 안 정해졌을 수 있는 것은 마지막 구간뿐이다. 그 구간 밖의 줄로 끝난 트랙은 기다리지 않는다
        start, end = self.ranges[-1]
        in_last_range = start - _TIME_EPS <= last <= end + _TIME_EPS
        return not in_last_range or self._range_closed()

    def _waiting_before(self, limit: float) -> bool:
        """한계 시각까지 줄을 낸 트랙 가운데 아직 판정되지 않은 것이 있는지."""
        return any(
            first <= limit
            for track_id, first in self._first.items()
            if track_id not in self._judged
        )
