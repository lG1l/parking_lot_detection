"""후보마다 Codex 서브 에이전트에게 줄 꾸러미를 만든다. 넣는 것은 서비스의 VLM 요청과 같다.

서비스와 같은 함수(pipeline.vlm.request.build_request)로 요청을 만든 뒤 그 요청을 파일로 푼다.
    지시문.md   요청의 시스템 글. [답하는 방법]만 "답 파일을 쓴다"로 바꾼다
    안내.md     요청의 사용자 내용을 순서대로 적은 것. 사진 자리에는 파일 이름을 적는다
    guide.jpg · f01.jpg …   요청에 넣는 JPEG 그대로다 (다시 압축하지 않는다)
API를 부르지 않는다. Codex에 넘기는 것은 팀장이 한다.

읽는 것
    local_storage/evaluation/kpi/2차_유력시점_개선_후/후보구간 탐지/<사고|비사고>/<방향>/<자리>/<클립>/
    영상과 입력 JSON (run_candidates.py와 같은 자리)
쓰는 것 (<출력 폴더> 아래)
    VLM 점수화/지시문.md
    VLM 점수화/꾸러미/p3fa91c07/ …   후보 하나에 폴더 하나. 클립 이름·방향·자리·클래스가 없다
    채점용/꾸러미_정답표.csv      번호와 클립을 잇는 표. 서브 에이전트에게 주지 않는다
    실행기록.log

규칙
    번호는 시드와 (클립, 후보 번호)로만 정해진다. 사고와 비사고를 따로 내보내도 번호가 바뀌지 않고,
    번호로 클래스를 알 수 없다.
    실패한 클립과 후보가 없는 클립은 꾸러미가 없다. 프레임이 빈 후보는 만들지 않고 기록에 적는다.
    만들 꾸러미 폴더가 하나라도 이미 있으면 시작하지 않는다 (덮어쓰지 않는다).
    지시문.md가 이미 있는데 내용이 다르면 멈춘다 (두 클래스가 같은 지시문으로 점수를 받아야 한다).
    정답표는 있던 줄에 새 줄을 더한다.
    클립 수를 주지 않으면 그 클래스의 클립이 모두 끝났거나 실패했을 때만 돈다.

실행 (pipeline/ 폴더에서):
    uv run python ../evaluation/kaggle/export_packages.py <출력 폴더> <accident|non_accident> [묶음마다 시범으로 낼 클립 수]
"""

import base64
import csv
import hashlib
import sys
from datetime import datetime
from pathlib import Path

from run_candidates import CLASSES, DETECTION_DIR, FAILED_NAME, find_clips, git

from pipeline.candidates.s1_base.inputs import load_input
from pipeline.candidates.s1_base.preview import video_size
from pipeline.candidates.s1_base.roi import build_roi
from pipeline.chain import CANDIDATES_NAME, DIR_CANDIDATES
from pipeline.vlm.frames import iter_candidate_frames, load_candidates
from pipeline.vlm.request import SCORE_TOOL, build_request

# 꾸러미 번호에 섞는 시드. 바꾸면 번호가 모두 바뀐다
SEED = 20261202
# 꾸러미 번호의 16진수 글자 수
NUMBER_LENGTH = 8
KEY_FIELDS = ["package", "clip", "cls", "dir", "slot", "candidate", "frames"]

SCORING_DIR = "VLM 점수화"
PACKAGES_DIR = "꾸러미"
KEY_DIR = "채점용"
KEY_NAME = "꾸러미_정답표.csv"
PROMPT_NAME = "지시문.md"
GUIDE_NAME = "안내.md"
LOG_NAME = "실행기록.log"
REQUEST_FILE = "pipeline/src/pipeline/vlm/request.py"

# 지시문에서 바꾸는 절의 제목
ANSWER_HEADING = "[답하는 방법]"
_FIELDS = SCORE_TOOL["function"]["parameters"]["properties"]
# 서브 에이전트는 도구를 부를 수 없어 답을 파일로 받는다. 칸의 뜻은 점수 제출 도구의 설명 그대로다
ANSWER_TEXT = f"""\
{ANSWER_HEADING}
자료는 이 폴더의 `{GUIDE_NAME}`에 순서대로 적혀 있다. `[이미지: 파일 이름]` 줄은 그 자리에 놓인 사진이다. \
위에서부터 차례로 모두 열어 본다. 이 폴더 밖의 파일은 읽지 않는다.
답은 이 폴더에 `답.json` 파일 하나로 쓴다. 내용은 `{{"reason": "...", "score": 0}}` 꼴의 JSON이다.
- reason: {_FIELDS["reason"]["description"]}
- score: {_FIELDS["score"]["description"]}
근거(reason)를 한국어 1~2문장으로 먼저 쓰고, 그 근거에 맞는 점수(score)를 적는다.
"""

Key = tuple[str, int]  # (클립 이름, 후보 번호)


def number_packages(keys: list[Key], seed: int) -> dict[Key, str]:
    """후보마다 꾸러미 번호를 붙인다. 번호는 시드와 (클립, 후보 번호)로만 정해진다.

    같이 넣은 다른 후보와 상관없으므로 사고와 비사고를 따로 내보내도 같은 번호가 나온다.
    """
    numbers = {}
    for clip, candidate in keys:
        digest = hashlib.sha256(f"{seed}/{clip}/{candidate}".encode()).hexdigest()
        numbers[(clip, candidate)] = "p" + digest[:NUMBER_LENGTH]
    if len(set(numbers.values())) != len(numbers):
        raise ValueError("꾸러미 번호가 겹친다. NUMBER_LENGTH를 늘린다")
    return numbers


def instruction_text(system_prompt: str) -> str:
    """요청의 시스템 글에서 [답하는 방법]만 바꾼 지시문. 그 앞의 글자는 그대로다."""
    return system_prompt[: system_prompt.index(ANSWER_HEADING)] + ANSWER_TEXT


def unpack_request(request: dict, folder: Path) -> int:
    """요청의 사용자 내용을 순서대로 폴더에 풀고 판정 프레임 장수를 돌려준다.

    글은 안내.md에 적고, 사진은 base64를 풀어 그 바이트 그대로 쓴다. 첫 사진이 안내 프레임이다.
    """
    folder.mkdir(parents=True)
    lines = []
    images = 0
    for part in request["messages"][1]["content"]:
        if part["type"] == "text":
            lines.append(part["text"])
            continue
        name = "guide.jpg" if images == 0 else f"f{images:02d}.jpg"
        data = part["image_url"]["url"].split(",", 1)[1]
        (folder / name).write_bytes(base64.b64decode(data))
        lines.append(f"[이미지: {name}]")
        images += 1
    (folder / GUIDE_NAME).write_text("\n\n".join(lines) + "\n", encoding="utf-8")
    return images - 1


def find_done_clips(cls: str, per_group: int | None) -> tuple[list[dict], int]:
    """그 클래스에서 후보가 있는 클립의 목록과, 아직 끝나지 않은 클립 수를 돌려준다.

    per_group이 있으면 묶음마다 후보가 있는 클립을 이름순으로 그만큼만 고른다.
    """
    out_name, inputs_dir = CLASSES[cls]
    clips = []
    not_run = 0
    taken: dict[tuple[str, str], int] = {}
    for video in find_clips(cls, None):
        direction, slot = video.parts[-4], video.parts[-3]
        clip_dir = DETECTION_DIR / out_name / direction / slot / video.stem
        candidates_path = clip_dir / DIR_CANDIDATES / CANDIDATES_NAME
        if not candidates_path.exists():
            not_run += not (clip_dir / FAILED_NAME).exists()
            continue
        count = len(load_candidates(str(candidates_path)))
        if count == 0 or (per_group and taken.get((direction, slot), 0) >= per_group):
            continue
        taken[(direction, slot)] = taken.get((direction, slot), 0) + 1
        clips.append(
            {
                "clip": video.stem,
                # 클립 이름 220510_LA_0001의 둘째 글자: A 사고, V·S·W 비사고
                "cls": video.stem.split("_")[1][1],
                "dir": direction,
                "slot": slot,
                "video": str(video),
                "input": str(inputs_dir / f"{video.stem}.json"),
                "candidates": str(candidates_path),
                "count": count,
            }
        )
    return clips, not_run


def run(out_dir: Path, cls: str, per_group: int | None) -> int:
    packages_dir = out_dir / SCORING_DIR / PACKAGES_DIR
    prompt_path = out_dir / SCORING_DIR / PROMPT_NAME
    key_path = out_dir / KEY_DIR / KEY_NAME
    clips, not_run = find_done_clips(cls, per_group)
    if per_group is None and not_run:
        print(f"오류: 후보 탐지가 끝나지 않은 {cls} 클립이 {not_run}개 있다. 모두 끝난 뒤 돌린다")
        return 1
    numbers = number_packages(
        [(clip["clip"], n) for clip in clips for n in range(1, clip["count"] + 1)], SEED
    )
    old_rows = []
    if key_path.exists():
        with open(key_path, encoding="utf-8", newline="") as f:
            old_rows = list(csv.DictReader(f))
    taken = {row["package"] for row in old_rows}
    if packages_dir.exists():
        taken |= {folder.name for folder in packages_dir.iterdir()}
    exists = sorted(taken & set(numbers.values()))
    if exists:
        print(f"오류: 만들 꾸러미 {len(exists)}개가 이미 있다 (덮어쓰지 않는다): {exists[:5]} …")
        return 1

    out_dir.mkdir(parents=True, exist_ok=True)
    log_path = out_dir / LOG_NAME

    def log(text: str) -> None:
        line = f"{datetime.now():%Y-%m-%d %H:%M:%S} {text}"
        print(line, flush=True)
        with open(log_path, "a", encoding="utf-8") as f:
            f.write(line + "\n")

    total = sum(clip["count"] for clip in clips)
    dirty = "있다" if git("status", "--porcelain", "--", REQUEST_FILE) else "없다"
    log(
        f"시작 꾸러미 내보내기 {cls} · 클립 {len(clips)}개 · 후보 {total}개"
        f" · 커밋 {git('rev-parse', 'HEAD')} · {REQUEST_FILE}의 커밋되지 않은 변경 {dirty}"
        f" · 시드 {SEED} · 명령 {' '.join(sys.argv)}"
    )
    rows = []
    prompt = None
    for clip in clips:
        width, height = video_size(clip["video"])
        data = load_input(clip["input"], width, height)
        crop_rect = build_roi(data, (width, height)).crop.rect
        for candidate in iter_candidate_frames(clip["video"], clip["input"], clip["candidates"]):
            package = numbers[(clip["clip"], candidate.number)]
            if not candidate.frames:
                log(f"빈 후보 {clip['clip']} 후보 {candidate.number} ({package}) — 프레임이 없다")
                continue
            request = build_request(candidate, data, crop_rect)
            if prompt is None:
                prompt = instruction_text(request["messages"][0]["content"])
                if not prompt_path.exists():
                    prompt_path.parent.mkdir(parents=True, exist_ok=True)
                    prompt_path.write_text(prompt, encoding="utf-8")
                elif prompt_path.read_text(encoding="utf-8") != prompt:
                    log(f"멈춤 {PROMPT_NAME}가 이미 있는데 지금 지시문과 다르다. 만든 꾸러미 없음")
                    return 1
            frames = unpack_request(request, packages_dir / package)
            rows.append(
                {
                    "package": package,
                    "clip": clip["clip"],
                    "cls": clip["cls"],
                    "dir": clip["dir"],
                    "slot": clip["slot"],
                    "candidate": candidate.number,
                    "frames": frames,
                }
            )

    key_path.parent.mkdir(parents=True, exist_ok=True)
    all_rows = sorted(old_rows + rows, key=lambda row: row["package"])
    with open(key_path, "w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=KEY_FIELDS)
        writer.writeheader()
        writer.writerows(all_rows)
    log(
        f"끝 꾸러미 {len(rows)}개 (후보 {total}개 가운데 빈 후보 {total - len(rows)}개)"
        f" · 정답표 {len(all_rows)}줄 → {out_dir}"
    )
    return 0


if __name__ == "__main__":
    args = sys.argv[1:]
    if (
        len(args) not in (2, 3)
        or args[1] not in CLASSES
        or (len(args) == 3 and not args[2].isdigit())
    ):
        print(
            "사용법: python ../evaluation/kaggle/export_packages.py"
            " <출력 폴더> <accident|non_accident> [묶음마다 시범으로 낼 클립 수]"
        )
        sys.exit(2)
    sys.exit(run(Path(args[0]), args[1], int(args[2]) if len(args) == 3 else None))
