import pytest

from pipeline.candidates.s1_base.video import SAMPLING_FPS
from pipeline.candidates.s2_motion.channel_b import MOG2_STABLE_SEC
from pipeline.candidates.s3_tracks.yolo_switch import YOLO_AFTER_SEC, YOLO_BEFORE_SEC, YoloSwitch
from pipeline.candidates.s5_clips.candidate_clips import (
    CLIP_MARGIN_SEC,
    CLIP_MAX_SEC,
    MERGE_GAP_SEC,
    make_clips,
)
from pipeline.candidates.s5_clips.confirm_time import (
    REASON_EOF,
    REASON_GAP,
    ROUND_SLACK_SEC,
    TRACK_KEEP_SEC,
    ClipConfirmer,
)

FRAME = 1 / SAMPLING_FPS
_EPS = 1e-6

# Task.md 9절 표의 "100초"에 해당하는 시각. 안정 시각과 거슬러 올라가는 시간보다 충분히 뒤에 둔다
BASE = MOG2_STABLE_SEC + YOLO_BEFORE_SEC + 60


class _Video:
    """진짜 YoloSwitch로 켜고 끄기를 만들고, detect와 같은 방식으로 ClipConfirmer에 넣는다.

    motion: ROI 움직임이 있는 (시작, 끝) 목록
    tracks: 트랙 번호 → (시작, 끝). YOLO를 돌린 프레임 가운데 이 사이의 프레임마다 줄이 나온다
    kept: 트랙 번호 → 후보 구간 목록. 없는 트랙은 빠진 트랙이다
    """

    def __init__(self, motion, tracks, kept):
        self.motion = motion
        self.tracks = tracks
        self.kept = kept
        self.switch = YoloSwitch()
        self.confirmer = ClipConfirmer()
        self.judged_at = {}  # 트랙 번호 → 판정 대상으로 나온 프레임 시각
        self.confirmed = []
        self._next_index = 0
        self.now = 0.0

    def run(self, until_sec):
        """until_sec의 프레임까지 넣는다. 이어서 다시 부를 수 있다."""
        while self._next_index <= round(until_sec * SAMPLING_FPS):
            self.now = self._next_index / SAMPLING_FPS
            self._next_index += 1
            self._step(self.now)
        return self

    def finish(self):
        self.confirmer.finish(self.now)
        self._drain()
        return self

    def _step(self, t):
        opened = len(self.switch.ranges)
        decision = self.switch.step(t, any(s - _EPS <= t <= e + _EPS for s, e in self.motion))
        run_times = [*decision.backfill_times, t] if decision.run else []
        lines = [
            (track_id, run)
            for run in run_times
            for track_id, (start, end) in self.tracks.items()
            if start - _EPS <= run <= end + _EPS
        ]
        self.confirmer.step(t, run_times, opened < len(self.switch.ranges), lines)
        # 구간을 스스로 만든 값이 판정기의 구간과 늘 같아야 한다
        assert self.confirmer.ranges == [(r.start_sec, r.end_sec) for r in self.switch.ranges]
        self._drain()

    def _drain(self):
        for track_id in self.confirmer.due_tracks():
            assert track_id not in self.judged_at  # 한 트랙은 한 번만 나온다
            self.judged_at[track_id] = self.now
            self.confirmer.set_judged(track_id, self.kept.get(track_id, []))
        self.confirmed += self.confirmer.due_clips()

    def clips(self):
        return [c.clip for c in self.confirmed]


def _just_after(actual, limit_sec):
    """확정선이 limit_sec를 넘은 첫 프레임인지. 꺼진 동안의 확정선은 프레임 시각 − 거슬러 올라가는 시간이다.

    딱 같아지는 프레임은 소수 오차로 어느 쪽이든 될 수 있어, 한 프레임 앞은 아니고 한 프레임 뒤에는 나왔는지만 본다.
    """
    frame_sec = limit_sec + YOLO_BEFORE_SEC
    return frame_sec - FRAME / 2 < actual < frame_sec + FRAME * 1.5


def _range_end(motion_end):
    return motion_end + YOLO_AFTER_SEC


def test_꺼진_뒤_다시_켜져_같은_구간이_늘어나면_늘어난_끝으로_판정한다():
    # 테스트 1: 구간이 BASE에 끝난 듯 보이다가 5초 뒤 다시 움직여 같은 구간이 늘어난다
    again = BASE + YOLO_BEFORE_SEC / 2
    motion = [(BASE - 20, BASE - YOLO_AFTER_SEC), (again, again)]
    video = _Video(motion, {1: (BASE - 20, BASE)}, {1: [(BASE - 20, BASE - 10)]})

    video.run(again - FRAME)
    assert video.judged_at == {}

    video.run(again + 60)
    # 새 구간이 열리지 않고 끝만 늘어났다
    assert video.confirmer.ranges[-1] == pytest.approx(
        (BASE - 20 - YOLO_BEFORE_SEC, _range_end(again))
    )
    assert _just_after(video.judged_at[1], _range_end(again))


def test_구간이_끝나고_다시_켜지지_않으면_트랙을_판정하고_묶음을_gap으로_확정한다():
    # 테스트 2: 구간은 BASE에 끝나고 묶음은 그보다 2초 앞에서 끝난다
    bundle = (BASE - 10, BASE - 2)
    video = _Video([(BASE - 20, BASE - YOLO_AFTER_SEC)], {1: (BASE - 12, BASE)}, {1: [bundle]})
    video.run(BASE + 60)

    assert _just_after(video.judged_at[1], BASE + TRACK_KEEP_SEC)
    assert [c.reason for c in video.confirmed] == [REASON_GAP]
    assert _just_after(
        video.confirmed[0].confirmed_sec, bundle[1] + MERGE_GAP_SEC + ROUND_SLACK_SEC
    )
    assert video.clips() == make_clips(video.kept, video.now)


def test_다음_구간으로_이어진_트랙은_그_구간이_끝난_뒤에_한_번만_판정한다():
    # 테스트 3: 구간 A가 BASE에 끝나고 구간 B가 0.3초 뒤에 시작한다 (꺼지고 10.3초 뒤에 켜진다).
    # Task.md 표의 99초·100.5초는 1.5초 떨어져 추적기가 잇지 못하므로, 줄을 A의 끝과 B 안에 둔다
    on_again = BASE + YOLO_BEFORE_SEC + 3 * FRAME
    motion = [(BASE - 20, BASE - YOLO_AFTER_SEC), (on_again, on_again)]
    tracks = {1: (BASE - 1, BASE + 5 * FRAME), 2: (BASE - 5, BASE - 2)}
    video = _Video(motion, tracks, {})

    video.run(on_again - FRAME)
    # 구간 A에서 끝난 트랙은 구간 B가 열리기 전에 판정한다. 이어질 수 있는 트랙은 아직이다
    assert list(video.judged_at) == [2]

    video.run(on_again + 60)
    assert len(video.confirmer.ranges) == 3  # 영상 시작 구간, A, B
    assert video.confirmer.ranges[-1][0] == pytest.approx(BASE + 3 * FRAME)
    assert _just_after(video.judged_at[1], _range_end(on_again))


def test_긴_묶음의_마지막_클립과_겹치는_새_트랙을_기다렸다가_확정한다():
    # 테스트 4 (D-430의 예): 묶음 58초, 구간이 끝나고 10.5초 뒤 다시 켜져 새 트랙이 묶음 끝 3초 뒤부터 움직인다
    first = (BASE, BASE + 2 * CLIP_MAX_SEC - 2)
    range_end = first[1] + 2
    on_again = range_end + YOLO_BEFORE_SEC + 5 * FRAME
    second = (range_end + 1, range_end + YOLO_BEFORE_SEC)
    motion = [(BASE, range_end - YOLO_AFTER_SEC), (on_again, on_again)]
    video = _Video(motion, {1: first, 2: second}, {1: [first], 2: [second]})

    video.run(on_again - FRAME)
    assert video.confirmed == []
    video.run(on_again + 60)

    # 새 트랙이 판정되기 전에는 앞 묶음이 확정되지 않는다
    assert video.confirmed[0].confirmed_sec >= video.judged_at[2]
    first_clips = [c.clip for c in video.confirmed if c.confirmed_sec == video.judged_at[2]]
    assert len(first_clips) == 3
    # 새 트랙은 묶음에 붙지 않지만 마지막 클립의 뒤 여유와 겹쳐 그 클립에 든다 (D-333 나-9)
    assert first_clips[0].track_ids == [1]
    assert first_clips[-1].track_ids == [1, 2]
    assert video.clips() == make_clips(video.kept, video.now)


def _reopened(second_kept):
    """테스트 5: 묶음 10초(구간은 그 2초 뒤에 끝남), 다시 열린 구간의 트랙이 묶음 끝 5초 뒤부터 5초 움직인다."""
    first = (BASE, BASE + 10)
    second = (BASE + 15, BASE + 20)
    on_again = BASE + 24
    motion = [(BASE, BASE + 12 - YOLO_AFTER_SEC), (on_again, on_again)]
    kept = {1: [first], 2: [second]} if second_kept else {1: [first]}
    return _Video(motion, {1: first, 2: second}, kept), on_again


@pytest.mark.parametrize("second_kept", [True, False])
def test_다시_열린_구간의_트랙이_판정될_때까지_묶음을_확정하지_않는다(second_kept):
    video, on_again = _reopened(second_kept)
    video.run(on_again + 60)

    assert _just_after(video.judged_at[2], _range_end(on_again))
    assert video.confirmed[0].confirmed_sec >= video.judged_at[2]
    assert len(video.confirmed) == 1
    clip = video.confirmed[0].clip
    # 남으면 두 구간이 한 묶음이고, 빠지면 앞 구간만의 묶음이다
    bundle_end = BASE + 20 if second_kept else BASE + 10
    assert (clip.start_sec, clip.end_sec) == pytest.approx(
        (BASE - CLIP_MARGIN_SEC, bundle_end + CLIP_MARGIN_SEC)
    )
    assert clip.track_ids == ([1, 2] if second_kept else [1])
    assert video.clips() == make_clips(video.kept, video.now)


def test_영상이_끝나면_남은_트랙과_묶음을_모두_eof로_확정한다():
    # 테스트 5의 끝: 다시 열린 구간이 아직 열려 있을 때 영상이 끝난다
    video, on_again = _reopened(second_kept=True)
    video.run(on_again + 1)
    assert video.confirmed == []
    assert 2 not in video.judged_at

    video.finish()
    assert set(video.judged_at) == {1, 2}
    assert [c.reason for c in video.confirmed] == [REASON_EOF]
    # 클립 끝을 영상 길이로 자르는 것은 여기서만 필요하다
    assert video.clips() == make_clips(video.kept, video.now)
    assert video.clips()[0].end_sec == pytest.approx(video.now)


@pytest.mark.parametrize(
    ("yolo_on", "first_line", "judged_range", "expected"),
    [
        # D-435의 하한 예시 표. 100초에 해당하는 시각이 BASE다
        (False, None, None, BASE - YOLO_BEFORE_SEC),  # 기다리는 것 없음 → 확정선
        (True, BASE - 28, None, BASE - 28),  # 판정 안 된 트랙의 첫 줄
        (False, BASE - 60, (BASE - 60, BASE - 45), BASE - 60),  # 확정 안 된 묶음의 시작
    ],
)
def test_하한은_가장_이른_시각에서_클립_앞뒤_여유와_반올림_여유를_뺀다(
    yolo_on, first_line, judged_range, expected
):
    confirmer = ClipConfirmer()
    lines = [] if first_line is None else [(1, first_line)]
    confirmer.step(BASE, [BASE] if yolo_on else [], yolo_on, lines)
    if judged_range is not None:
        # 판정은 끝났지만 due_clips()를 부르기 전이라 묶음이 아직 확정되지 않았다
        confirmer.set_judged(1, [judged_range])

    assert confirmer.keep_from_sec() == pytest.approx(expected - CLIP_MARGIN_SEC - ROUND_SLACK_SEC)
