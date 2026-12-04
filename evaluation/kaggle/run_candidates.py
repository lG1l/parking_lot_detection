"""Kaggle 클립마다 후보 탐지(트랙 → 트랙 빼기 → 후보 목록)를 돌려 KPI 측정 폴더에 쓴다.

서비스와 같은 함수(pipeline.chain.run_detection_job)를 그대로 부른다. 룰과 상수는 건드리지 않는다.

읽는 것
    영상   local_storage/evaluation/<accident|non_accident>/<방향>/<자리>/videos/<클립>.mp4
    입력   사고는 evaluation/kaggle/kaggle_inputs/<클립>.json,
           비사고는 evaluation/kaggle/kaggle_non_accident_inputs/<클립>.json
쓰는 것
    local_storage/evaluation/kpi/2차_유력시점_개선_후/후보구간 탐지/<사고|비사고>/<방향>/<자리>/<클립>/
        2_tracks · 3_filter · 4_candidates (후보가 없어도 빈 candidates.jsonl이 생긴다)
    local_storage/evaluation/kpi/2차_유력시점_개선_후/실행기록.log (잰 커밋, 명령, 클립별 결과)

규칙
    이미 candidates.jsonl이 있는 클립은 건너뛴다. 다시 만들려면 그 클립 폴더를 지우고 돌린다.
    클립 하나가 알려진 오류로 실패하면 그 폴더에 failed.txt를 쓰고 다음 클립으로 넘어간다.
    실패한 클립을 스스로 다시 돌리지 않는다.
    pipeline/src/pipeline/candidates에 커밋되지 않은 변경이 있으면 시작하지 않는다
    (사고와 비사고를 같은 코드로 재기 위해서다).

실행 (pipeline/ 폴더에서):
    uv run python ../evaluation/kaggle/run_candidates.py <accident|non_accident> <YOLO 가중치> [묶음마다 돌릴 클립 수]
"""

import subprocess
import sys
from datetime import datetime
from pathlib import Path

from pipeline.candidates.s1_base.crop import CropError
from pipeline.candidates.s1_base.inputs import InputError
from pipeline.candidates.s1_base.roi import RoiError
from pipeline.candidates.s3_tracks.channel_a import ModelError
from pipeline.candidates.s4_filter.filter_preview import PreviewError
from pipeline.chain import CANDIDATES_NAME, DIR_CANDIDATES, run_detection_job

ROOT = Path(__file__).resolve().parents[2]
CLIPS_DIR = ROOT / "local_storage" / "evaluation"
# 1차(유력 시점 개선 전) 결과는 local_storage/evaluation/kpi/1차_유력시점_개선_전에 있다
OUT_DIR = CLIPS_DIR / "kpi" / "2차_유력시점_개선_후"
DETECTION_DIR = OUT_DIR / "후보구간 탐지"
LOG_PATH = OUT_DIR / "실행기록.log"
CODE_DIR = "pipeline/src/pipeline/candidates"
FAILED_NAME = "failed.txt"

# 클래스 폴더 → (출력 폴더 이름, 입력 폴더)
CLASSES = {
    "accident": ("사고", ROOT / "evaluation" / "kaggle" / "kaggle_inputs"),
    "non_accident": ("비사고", ROOT / "evaluation" / "kaggle" / "kaggle_non_accident_inputs"),
}

# 클립 하나에서 끝나는 오류. 이 밖의 오류는 버그라 잡지 않고 멈춘다
CLIP_ERRORS = (InputError, CropError, RoiError, ModelError, PreviewError, FileNotFoundError)


def log(text: str) -> None:
    """화면과 실행 기록 파일에 같은 줄을 쓴다."""
    line = f"{datetime.now():%Y-%m-%d %H:%M:%S} {text}"
    print(line, flush=True)
    with open(LOG_PATH, "a", encoding="utf-8") as f:
        f.write(line + "\n")


def git(*args: str) -> str:
    return subprocess.run(
        ["git", *args], cwd=ROOT, capture_output=True, text=True, check=True
    ).stdout.strip()


def find_clips(cls: str, per_group: int | None) -> list[Path]:
    """묶음(방향/자리)마다 이름순으로 클립을 모은다. per_group이 있으면 묶음마다 앞의 그만큼만."""
    clips: list[Path] = []
    for group_dir in sorted((CLIPS_DIR / cls).glob("*/*/videos")):
        videos = sorted(group_dir.glob("*.mp4"))
        clips.extend(videos[:per_group] if per_group else videos)
    return clips


def run(cls: str, weights_path: str, per_group: int | None) -> int:
    out_name, inputs_dir = CLASSES[cls]
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    if git("status", "--porcelain", "--", CODE_DIR):
        print(f"오류: {CODE_DIR}에 커밋되지 않은 변경이 있다. 커밋한 뒤 다시 돌린다")
        return 1

    clips = find_clips(cls, per_group)
    log(
        f"시작 {cls} 클립 {len(clips)}개 · 커밋 {git('rev-parse', 'HEAD')} · 명령 {' '.join(sys.argv)}"
    )
    done = skipped = failed = 0
    for video in clips:
        direction, slot = video.parts[-4], video.parts[-3]
        clip_dir = DETECTION_DIR / out_name / direction / slot / video.stem
        if (clip_dir / DIR_CANDIDATES / CANDIDATES_NAME).exists():
            skipped += 1
            continue
        try:
            run_detection_job(
                str(video), str(inputs_dir / f"{video.stem}.json"), weights_path, str(clip_dir)
            )
        except CLIP_ERRORS as e:
            failed += 1
            clip_dir.mkdir(parents=True, exist_ok=True)
            (clip_dir / FAILED_NAME).write_text(f"{type(e).__name__}: {e}\n", encoding="utf-8")
            log(f"실패 {video.stem} — {type(e).__name__}: {e}")
            continue
        (clip_dir / FAILED_NAME).unlink(missing_ok=True)
        done += 1
        with open(clip_dir / DIR_CANDIDATES / CANDIDATES_NAME, encoding="utf-8") as f:
            count = sum(1 for line in f if line.strip())
        log(f"완료 {video.stem} 후보 {count}개 ({done + skipped + failed}/{len(clips)})")
    log(f"끝 {cls} · 새로 돈 것 {done} · 건너뛴 것 {skipped} · 실패 {failed}")
    return 0


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4) or sys.argv[1] not in CLASSES:
        print(
            "사용법: python ../evaluation/kaggle/run_candidates.py"
            " <accident|non_accident> <YOLO 가중치> [묶음마다 돌릴 클립 수]"
        )
        sys.exit(2)
    sys.exit(run(sys.argv[1], sys.argv[2], int(sys.argv[3]) if len(sys.argv) == 4 else None))
