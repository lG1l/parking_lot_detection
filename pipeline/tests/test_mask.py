"""8-다 가리기 (D-347). 영상·모델 없이 돈다."""

from types import SimpleNamespace

import numpy as np
import pytest

from pipeline.deidentify import mask
from pipeline.deidentify.clips import ClipFrame
from pipeline.deidentify.mask import (
    blur_box,
    blur_sigma,
    boxes_at,
    expand_box,
    load_boxes,
    mask_frame,
    to_display_box,
)

# 처리 시간 기록기를 연 채로 돌린다 (D-449)
pytestmark = pytest.mark.usefixtures("timing_lines")

# 보여줄 크롭 (1차_보임_1변, 짝수로 맞춘 값). 크기 924×520
DISPLAY = (655, 336, 1579, 856)


def test_box_moves_to_display_coordinates():
    assert to_display_box([700, 400, 760, 430], DISPLAY) == [45, 64, 105, 94]


def test_box_is_cut_to_display_or_dropped():
    # 왼쪽 위에 걸친 박스는 크롭 안쪽만 남는다
    assert to_display_box([640, 330, 670, 350], DISPLAY) == [0, 0, 15, 14]
    # 크롭 밖에만 있는 박스
    assert to_display_box([600, 300, 650, 330], DISPLAY) is None
    # 경계에 닿기만 한 박스 (넓이가 없다)
    assert to_display_box([600, 400, 655, 430], DISPLAY) is None


def test_sigma_is_half_of_short_side_before_cut():
    assert blur_sigma([100, 100, 160, 130]) == pytest.approx(15.0)  # 60×30
    assert blur_sigma([100, 100, 109, 110]) == pytest.approx(4.5)  # 9×10
    # 걸친 박스도 자르기 전 높이 30으로 잰다
    assert blur_sigma([640, 330, 670, 360]) == pytest.approx(15.0)


def test_blur_changes_only_inside_box():
    # 0과 255가 한 열씩 번갈아 나오는 줄무늬
    image = np.zeros((40, 40, 3), dtype=np.uint8)
    image[:, 1::2] = 255
    before = image.copy()

    blur_box(image, [10, 10, 30, 30], 10.0)

    inside = np.zeros((40, 40), dtype=bool)
    inside[10:30, 10:30] = True
    assert np.array_equal(image[~inside], before[~inside])
    assert image[inside].min() > 0
    assert image[inside].max() < 255


def test_boxes_are_found_by_rounded_time(tmp_path):
    path = tmp_path / "deid_boxes.jsonl"
    det = {"cls": "face", "bbox": [1012, 455, 1031, 478], "conf": 0.412}
    path.write_text(
        '{"t": 104.4083, "dets": [{"cls": "face", "bbox": [1012, 455, 1031, 478], "conf": 0.412}]}\n'
        '{"t": 104.4418, "dets": []}\n'
    )
    table = load_boxes(str(path))

    assert boxes_at(table, 104.40834) == [det]
    assert boxes_at(table, 104.44181) == []


def test_box_grows_ten_percent_on_each_side():
    assert expand_box([100, 100, 140, 150]) == [96, 95, 144, 155]  # 40×50
    assert expand_box([100, 100, 109, 110]) == [99, 99, 110, 111]  # 9×10, 올림해 1픽셀씩


def test_mask_frame_blurs_expanded_box_and_cuts_at_screen_edge():
    rng = np.random.default_rng(0)
    image = rng.integers(0, 256, (60, 80, 3), dtype=np.uint8)
    before = image.copy()
    # 20×20 박스가 2픽셀씩 커진다. 왼쪽·위는 화면 끝(0)에서 잘린다
    counts = mask_frame(image, [{"cls": "face", "bbox": [1, 1, 21, 21]}], (0, 0, 80, 60))
    assert counts == (1, 0, 0, 0)
    changed = np.argwhere((image != before).any(axis=2))
    assert changed.min(axis=0).tolist() == [0, 0]
    assert changed.max(axis=0).tolist() == [22, 22]


def test_mask_frame_counts_whole_person_boxes_apart():
    image = np.zeros((60, 80, 3), dtype=np.uint8)
    dets = [
        {"cls": "plate", "bbox": [5, 5, 15, 15]},
        {"cls": "person", "bbox": [30, 10, 50, 50], "kind": "fallback"},
    ]

    assert mask_frame(image, dets, (0, 0, 80, 60)) == (0, 1, 1, 0)


def test_whole_person_box_is_blurred_at_two_thirds_of_face_strength(monkeypatch):
    sigmas = []
    monkeypatch.setattr(mask, "blur_box", lambda image, box, sigma: sigmas.append(sigma))
    image = np.zeros((200, 200, 3), dtype=np.uint8)
    box = [20, 20, 80, 180]  # 짧은 변 60
    dets = [{"cls": "face", "bbox": box}, {"cls": "person", "bbox": box, "kind": "fallback"}]

    mask_frame(image, dets, (0, 0, 200, 200))

    assert sigmas == [pytest.approx(30), pytest.approx(20)]


def test_run_mask_records_one_line_per_frame_read_blurred_and_written(
    tmp_path, monkeypatch, timing_lines
):
    """영상·ffmpeg 없이 run_mask를 돌려 처리 시간 기록의 줄 수를 본다 (D-449)."""
    # 후보 1은 10~11초, 후보 2는 11~12초. 11초 프레임은 두 후보에 다 들어간다
    frames = [
        ClipFrame(10.0, np.zeros((40, 60, 3), np.uint8), [1]),
        ClipFrame(11.0, np.zeros((40, 60, 3), np.uint8), [1, 2]),
        ClipFrame(12.0, np.zeros((40, 60, 3), np.uint8), [2]),
    ]
    written: list[str] = []

    class FakeWriter:
        def __init__(self, out_path, *args):
            self.out_path = out_path

        def write(self, image):
            written.append(self.out_path)

        def close(self):
            pass

    display = SimpleNamespace(rect=(0, 0, 60, 40))
    monkeypatch.setattr(mask, "video_size", lambda path: (60, 40))
    monkeypatch.setattr(mask, "video_fps", lambda path: 30.0)
    monkeypatch.setattr(mask, "load_input", lambda *args: None)
    monkeypatch.setattr(mask, "build_roi", lambda *args: SimpleNamespace(display=display))
    monkeypatch.setattr(mask, "load_clips", lambda path: [(10.0, 11.0), (11.0, 12.0)])
    monkeypatch.setattr(mask, "load_boxes", lambda path: {f.time_sec: [] for f in frames})
    monkeypatch.setattr(mask, "iter_clip_frames", lambda *args: iter(frames))
    monkeypatch.setattr(mask, "H264Writer", FakeWriter)

    mask.run_mask("v.mp4", "in.json", "candidates.jsonl", "boxes.jsonl", str(tmp_path), None)

    lines = timing_lines()

    def clips_of(name: str) -> list:
        return [line.get("clip") for line in lines if line["name"] == name]

    assert len(written) == 4
    assert clips_of("mask.write") == [1, 1, 2, 2]  # 쓴 프레임 수만큼, 후보 번호가 붙는다
    assert clips_of("mask.close") == [1, 2]
    # 읽기와 흐리기는 프레임마다 한 줄이다. 한 프레임이 여러 후보에 들어가서 후보 번호는 붙이지 않는다
    assert clips_of("mask.read") == [None] * 3
    assert clips_of("mask.blur") == [None] * 3
