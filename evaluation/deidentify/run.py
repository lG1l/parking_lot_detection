"""비식별화 누락률 측정: 영상마다 서비스의 비식별화를 돌려 최종 가릴 박스를 쓴다 (09장 9.10).

    cd pipeline && uv run python -I ../evaluation/deidentify/run.py
        <chokepoint|agh> <YOLO 가중치> <UrbanAnonymizer 폴더> [영상 이름 ...]

prep.py가 만든 영상을 읽는다. 영상 하나마다:
  ① 사람 추적: 초당 10장에 채널 A(YOLO·ByteTrack). 화면 전체를 넣고 늘 켠다 (D-390, D-393, D-395)
  ② 얼굴·번호판 탐지: 모든 프레임에 detect_frame. 화면 전체를 넣는다 (D-390)
  ③ 틈 메우기·사람 전체 가리기: 서비스의 run_track 그대로
결과는 work/<데이터>/out/<영상 이름>/에 쓴다. mask_boxes.jsonl이 있는 영상은 건너뛴다.
서비스 코드가 fd9dcfa와 다르면 돌지 않는다 (D-399).
"""

import contextlib
import io
import json
import os
import subprocess
import sys
import time
from pathlib import Path

import cv2

from pipeline.candidates.s1_base.crop import Crop, crop_frame
from pipeline.candidates.s1_base.video import iter_analysis_times
from pipeline.candidates.s3_tracks.channel_a import open_channel_a, process_frame
from pipeline.deidentify.detect import detect_frame, load_detector, make_line
from pipeline.deidentify.track import run_track

ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / "local_storage" / "evaluation" / "deidentify" / "work"
SERVICE_COMMIT = "fd9dcfa"

# 데이터 → (영상 폴더, 원본 크기, 채널 A에 넣는 줄인 크기 D-393)
DATASETS = {
    "chokepoint": (WORK / "chokepoint" / "videos", (800, 600), (640, 480)),
    "agh": (ROOT / "local_storage" / "evaluation" / "deidentify" / "agh" / "videos", (1280, 720), (640, 360)),
}


def fail(message: str):
    sys.exit(f"멈춤: {message}")


def check_service_commit():
    """pipeline/이 fd9dcfa와 같고 커밋하지 않은 변경이 없는지 본다 (D-399)."""
    def git(*args):
        return subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, text=True)

    diff = git("diff", "--quiet", SERVICE_COMMIT, "--", "pipeline/")
    status = git("status", "--porcelain", "--", "pipeline/")
    if diff.returncode != 0 or status.returncode != 0 or status.stdout.strip():
        fail(f"pipeline/이 {SERVICE_COMMIT}과 다르거나 커밋하지 않은 변경이 있습니다")


def run_video(video: Path, size, reduced, channel, detector, model_dir: str, out_dir: Path):
    """영상 하나의 ①②③. 다 끝나야 mask_boxes.jsonl이 생긴다."""
    width, height = size
    crop = Crop((0, 0, width, height), reduced)
    analysis = {round(t, 4) for t in iter_analysis_times(str(video))}
    channel.tracker.reset()  # 서비스도 영상마다 추적기를 새로 만든다

    out_dir.mkdir(parents=True, exist_ok=True)
    tracks_path, boxes_path = out_dir / "tracks.jsonl", out_dir / "deid_boxes.jsonl"
    cap = cv2.VideoCapture(str(video))
    if not cap.isOpened():
        fail(f"영상을 열 수 없습니다: {video}")
    frames, last_t, fps = 0, -1.0, cap.get(cv2.CAP_PROP_FPS)
    try:
        with open(tracks_path, "w") as tracks_file, open(boxes_path, "w") as boxes_file:
            while True:
                ok, image = cap.read()
                if not ok:
                    break
                if image.shape[1::-1] != size:
                    fail(f"{video.name}: 크기가 {size}가 아닙니다")
                t = cap.get(cv2.CAP_PROP_POS_MSEC) / 1000.0
                if t <= last_t:  # AGH avi 마지막 두 장은 시각이 0.0으로 나온다. 앞 장 + 1/fps로 둔다
                    t = last_t + 1 / fps
                last_t = t
                if round(t, 4) in analysis:
                    lines, _, _ = process_frame(channel, crop_frame(image, crop), t, crop)
                    for line in lines:
                        tracks_file.write(json.dumps(line) + "\n")
                dets = detect_frame(detector, image, (0, 0, width, height), keep_low=True)
                boxes_file.write(make_line(t, dets) + "\n")
                frames += 1
    finally:
        cap.release()

    mask_path = out_dir / "mask_boxes.jsonl"
    tmp = out_dir / "mask_boxes.jsonl.tmp"
    with contextlib.redirect_stdout(io.StringIO()):  # 묶음마다 찍는 줄은 버린다
        run_track(str(video), model_dir, str(boxes_path), str(tmp), str(tracks_path))
    with open(tmp) as f:
        written = sum(1 for _ in f)
    if written != frames:
        fail(f"{video.name}: 프레임 {frames}장인데 가릴 박스 파일은 {written}줄입니다")
    os.replace(tmp, mask_path)
    return frames


def main():
    if len(sys.argv) < 4 or sys.argv[1] not in DATASETS:
        fail(__doc__)
    dataset, weights, model_dir, only = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
    check_service_commit()
    video_dir, size, reduced = DATASETS[dataset]
    videos = sorted(p for p in video_dir.iterdir() if p.suffix in (".mp4", ".avi"))
    if only:
        videos = [p for p in videos if p.stem in only or p.name in only]
        if len(videos) != len(only):
            fail(f"없는 영상이 있습니다: {only}")

    detector, device = load_detector(model_dir)
    channel = open_channel_a(Path(weights))
    print(f"장치 {device}, 영상 {len(videos)}개")
    for i, video in enumerate(videos, 1):
        out_dir = WORK / dataset / "out" / video.stem
        if (out_dir / "mask_boxes.jsonl").exists():
            continue
        started = time.perf_counter()
        frames = run_video(video, size, reduced, channel, detector, model_dir, out_dir)
        took = time.perf_counter() - started
        print(f"[{i}/{len(videos)}] {video.name}: {frames}장, {took:.1f}초 (장당 {took / frames:.3f}초)", flush=True)


if __name__ == "__main__":
    main()
