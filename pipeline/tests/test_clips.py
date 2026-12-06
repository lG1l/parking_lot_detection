import pytest

from pipeline.candidates.s1_base import nvdec
from pipeline.deidentify import clips as clips_module
from pipeline.deidentify.clips import (
    ClipError,
    H264Writer,
    check_first_frame_after_seek,
    clip_numbers_at,
    even_rect,
    iter_clip_frames,
    iter_range_frames,
    read_ranges,
    seek_target,
    video_encoder_args,
)

# 프레임 시각이 1/30초 간격인 영상. 0~120초
TIMES = [k / 30 for k in range(3601)]


def test_폭이나_높이가_홀수이면_오른쪽_아래쪽에서_1픽셀_줄인다():
    # 925×520 → 924×520
    assert even_rect((655, 336, 1580, 856)) == (655, 336, 1579, 856)
    # 800×450은 이미 짝수라 그대로다
    assert even_rect((414, 334, 1214, 784)) == (414, 334, 1214, 784)
    # 925×521 → 924×520
    assert even_rect((0, 0, 925, 521)) == (0, 0, 924, 520)


def test_시작_시각_이상_끝_시각_미만인_프레임을_모두_넣는다():
    picked = [t for t in TIMES if clip_numbers_at(t, [(38.7, 50.5)])]
    # 38.7 = 1161/30부터 50.4667 = 1514/30까지 354장. 50.5 = 1515/30은 넣지 않는다
    assert picked[0] == pytest.approx(38.7)
    assert picked[-1] == pytest.approx(1514 / 30)
    assert len(picked) == 354


def test_겹친_클립은_둘_다에_넣고_영상이_먼저_끝나면_거기까지만_넣는다():
    overlapped = [(241.0, 271.0), (268.0, 281.0)]
    assert clip_numbers_at(269.0, overlapped) == [1, 2]
    assert clip_numbers_at(250.0, overlapped) == [1]
    assert clip_numbers_at(275.0, overlapped) == [2]

    # 영상은 120초에 끝난다. 클립 115~125에는 115.0~120.0초의 151장만 들어간다
    picked = [t for t in TIMES if clip_numbers_at(t, [(115.0, 125.0)])]
    assert picked[0] == pytest.approx(115.0)
    assert picked[-1] == pytest.approx(120.0)
    assert len(picked) == 151


def test_읽을_구간은_겹치거나_맞닿는_클립을_합치고_시작순으로_놓는다():
    assert read_ranges([(10, 20), (15, 25)]) == [(10, 25)]
    assert read_ranges([(10, 20), (20, 30)]) == [(10, 30)]
    assert read_ranges([(10, 30), (12, 15)]) == [(10, 30)]
    # 순서가 뒤섞인 클립. 받은 목록은 바뀌지 않아 클립 번호가 그대로다
    clips = [(73.3, 83.3), (38.7, 50.6)]
    assert read_ranges(clips) == [(38.7, 50.6), (73.3, 83.3)]
    assert clips == [(73.3, 83.3), (38.7, 50.6)]
    assert clip_numbers_at(75.0, clips) == [1]


def test_건너뛸_시각이_지금까지_읽은_자리보다_뒤일_때만_건너뛴다():
    assert seek_target(0.0, 38.7) == pytest.approx(36.7)
    assert seek_target(0.0, 1.5) is None  # −0.5초는 처음보다 앞이다
    assert seek_target(0.0, 0.0) is None
    assert seek_target(50.6, 73.3) == pytest.approx(71.3)
    assert seek_target(50.6, 52.0) is None  # 50.0초는 이미 지났다


def test_건너뛴_뒤_첫_프레임이_구간_시작보다_앞이_아니면_오류다():
    check_first_frame_after_seek(36.71, 38.7)
    with pytest.raises(ClipError):
        check_first_frame_after_seek(38.7, 38.7)
    with pytest.raises(ClipError):
        check_first_frame_after_seek(38.74, 38.7)


def test_읽을_구간_안의_프레임은_어느_클립에든_드는_프레임과_같다():
    clips = [(10, 20), (20, 30), (25, 40)]
    in_clips = [t for t in TIMES if clip_numbers_at(t, clips)]
    in_ranges = [t for t in TIMES if clip_numbers_at(t, read_ranges(clips))]
    # 10초 이상 40초 미만. 30장 × 30초
    assert in_ranges == in_clips
    assert len(in_clips) == 900


def _frames_from_before(opened: list, closed: list):
    """구간 시작 2초 앞부터 TIMES의 (시각, 프레임)을 내주는 가짜 디코더. 연 구간과 닫은 구간을 적는다."""

    def open_range(start, end):
        opened.append((start, end))
        try:
            yield from ((t, f"gpu{t}") for t in TIMES if t >= start - 2.0)
        finally:
            closed.append((start, end))

    return open_range


def test_구간마다_새로_열어_읽어도_클립에_드는_프레임을_빠짐없이_한_번씩_내준다():
    # 순서가 뒤섞이고, 겹치고, 2초 안쪽에서 시작하는 클립
    clips = [(73.3, 83.3), (38.7, 50.6), (48.0, 55.0), (0.5, 3.0)]
    opened, closed = [], []
    frames = list(iter_range_frames(clips, _frames_from_before(opened, closed), str.upper))
    expected = [t for t in TIMES if clip_numbers_at(t, clips)]
    assert [frame.time_sec for frame in frames] == expected
    assert [frame.clip_numbers for frame in frames] == [clip_numbers_at(t, clips) for t in expected]
    # 화면은 그 시각의 프레임을 가져온 것이다
    assert [frame.image for frame in frames] == [f"GPU{t}" for t in expected]
    assert opened == read_ranges(clips)


def test_고르지_않은_프레임은_가져오지_않고_구간이_끝나면_닫은_뒤_다음_구간을_연다():
    clips = [(10, 11), (50, 51)]
    events = []

    def open_range(start, end):
        events.append(f"open {start}")
        try:
            yield from ((t, t) for t in TIMES if t >= start - 2.0)
        finally:
            events.append(f"close {start}")

    fetched = []

    def to_bgr(frame):
        fetched.append(frame)
        return frame

    frames = list(iter_range_frames(clips, open_range, to_bgr))
    assert events == ["open 10", "close 10", "open 50", "close 50"]
    # 구간 앞 2초와 구간 끝을 알려 준 프레임은 가져오지 않는다
    assert fetched == [frame.time_sec for frame in frames]
    assert len(frames) == 60


def test_영상이_구간_끝보다_먼저_끝나면_거기까지만_내주고_뒤의_구간은_열지_않는다():
    opened, closed = [], []
    clips = [(115.0, 125.0), (130.0, 140.0)]
    frames = list(iter_range_frames(clips, _frames_from_before(opened, closed), str.upper))
    # 영상은 120초에 끝난다. 115.0~120.0초의 151장
    assert len(frames) == 151
    assert opened == closed == [(115.0, 125.0)]


def test_받는_쪽이_도중에_그만두면_열어_둔_구간을_닫는다():
    opened, closed = [], []
    frames = iter_range_frames([(10, 20)], _frames_from_before(opened, closed), str.upper)
    next(frames)
    frames.close()
    assert closed == [(10, 20)]


def _fake_readers(monkeypatch: pytest.MonkeyPatch) -> None:
    """두 읽기를 이름만 내는 가짜로 바꾼다."""
    monkeypatch.setattr(clips_module, "_iter_clip_frames_cpu", lambda *args: iter(["cpu"]))
    monkeypatch.setattr(clips_module, "_iter_clip_frames_nvdec", lambda *args: iter(["nvdec"]))


def test_APP_MODE가_없으면_CPU로_읽는다(monkeypatch):
    _fake_readers(monkeypatch)
    monkeypatch.delenv("APP_MODE", raising=False)
    assert list(iter_clip_frames("v.mp4", [(10, 20)])) == ["cpu"]


def test_APP_MODE가_local이면_CPU로_읽는다(monkeypatch):
    _fake_readers(monkeypatch)
    monkeypatch.setenv("APP_MODE", "local")
    assert list(iter_clip_frames("v.mp4", [(10, 20)])) == ["cpu"]


def test_APP_MODE가_aws이면_NVDEC으로_읽는다(monkeypatch):
    _fake_readers(monkeypatch)
    monkeypatch.setenv("APP_MODE", "aws")
    assert list(iter_clip_frames("v.mp4", [(10, 20)])) == ["nvdec"]


def test_NVDEC_읽기는_2초_안쪽에서_시작하는_구간만_영상_처음부터_풀게_한다(monkeypatch):
    chunks = []

    def fake_decode(path, chunk):
        chunks.append((path, chunk.index, chunk.start_sec, chunk.end_sec))
        yield from ((t, t) for t in TIMES if t >= chunk.start_sec - 2.0)

    monkeypatch.setattr(nvdec, "_decode_from_before", fake_decode)
    monkeypatch.setattr(nvdec, "_to_bgr", lambda frame: frame)
    clips = [(38.7, 50.6), (1.5, 3.0), (2.5, 4.0), (73.3, 83.3)]
    frames = list(clips_module._iter_clip_frames_nvdec("v.mp4", clips))
    # 청크 번호가 0이면 찾아가지 않고 처음부터 푼다. 1이면 시작 2초 앞으로 찾아간다
    assert chunks == [("v.mp4", 0, 1.5, 4.0), ("v.mp4", 1, 38.7, 50.6), ("v.mp4", 1, 73.3, 83.3)]
    assert [frame.time_sec for frame in frames] == [t for t in TIMES if clip_numbers_at(t, clips)]


def test_NVDEC_디코더의_오류는_ClipError로_올린다(monkeypatch):
    def fake_decode(path, chunk):
        yield 36.7, "gpu"
        raise RuntimeError("찾아간 뒤 처음 푼 프레임이 청크 시작보다 앞이 아닙니다")

    monkeypatch.setattr(nvdec, "_decode_from_before", fake_decode)
    monkeypatch.setattr(nvdec, "_to_bgr", lambda frame: frame)
    with pytest.raises(ClipError, match="NVDEC"):
        list(clips_module._iter_clip_frames_nvdec("v.mp4", [(38.7, 50.6)]))


def _writer_command(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    """H264Writer가 띄우려는 ffmpeg 명령을 실제로 띄우지 않고 받아 온다."""
    commands = []

    class FakePopen:
        def __init__(self, command, **kwargs):
            commands.append(command)

    monkeypatch.setattr(clips_module.shutil, "which", lambda name: "/usr/bin/ffmpeg")
    monkeypatch.setattr(clips_module.subprocess, "Popen", FakePopen)
    H264Writer("out.mp4", (714, 402), 29.885, "v.mp4", (10.0, 20.0))
    return commands[0]


def _encoder_args(command: list[str]) -> list[str]:
    """명령에서 -c:v부터 -pix_fmt 앞까지 (영상 인코더 인자)."""
    start = command.index("-c:v")
    return command[start : command.index("-pix_fmt", start)]


def test_APP_MODE가_없으면_libx264_기본값으로_인코딩한다(monkeypatch):
    monkeypatch.delenv("APP_MODE", raising=False)
    command = _writer_command(monkeypatch)
    assert _encoder_args(command) == ["-c:v", "libx264"]


def test_APP_MODE가_local이면_libx264_기본값으로_인코딩한다(monkeypatch):
    monkeypatch.setenv("APP_MODE", "local")
    assert video_encoder_args() == ["-c:v", "libx264"]


def test_APP_MODE가_aws이면_NVENC_고정_화질로_인코딩한다(monkeypatch):
    monkeypatch.setenv("APP_MODE", "aws")
    command = _writer_command(monkeypatch)
    assert _encoder_args(command) == [
        "-c:v", "h264_nvenc", "-preset", "p4", "-rc", "vbr", "-cq", "30", "-b:v", "0",
    ]  # fmt: skip


def test_인코더가_달라도_픽셀_형식_소리_faststart는_그대로다(monkeypatch):
    for mode in ("local", "aws"):
        monkeypatch.setenv("APP_MODE", mode)
        command = _writer_command(monkeypatch)
        tail = command[command.index("-pix_fmt", command.index("-c:v")) :]
        assert tail == ["-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart", "out.mp4"]
