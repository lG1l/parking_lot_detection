"""비식별화 누락률 채점: 최종 가릴 박스가 정답 얼굴·번호판을 가렸는지 세어 보고서를 쓴다 (09장 9.10).

    cd pipeline && uv run python -I ../evaluation/deidentify/score.py [--reference]

prep.py가 만든 정답(work/<데이터>/gt/)과 run.py가 만든 가릴 박스(work/<데이터>/out/<영상>/mask_boxes.jsonl)를 읽는다.
  - mask_boxes.jsonl의 n번째 줄이 영상의 n번째 프레임이다.
  - 박스는 서비스의 expand_box로 키운 범위로 보고, x1 ≤ x < x2 · y1 ≤ y < y2면 안이다 (D-401).
  - 얼굴은 두 눈이 모두, 번호판은 네 점 박스의 중심이 어느 박스든 안에 있으면 가려진 것이다 (D-88, D-372).
결과는 evaluation/deidentify/results/<날짜>_<도구 커밋>/에 report.md와 missed.csv로 쓴다 (D-398).
실패 캡처는 놓친 프레임이 이어지는 묶음마다 첫 장만 local_storage 안에 쓴다. 실제 얼굴·번호판이 찍히므로 커밋하지 않는다.
--reference: 결과를 보고 설정을 고쳐 다시 잰 값이다. 보고서에 "참고, KPI 판정에 쓰지 않음"을 적는다 (D-396).
"""

import csv
import datetime
import json
import subprocess
import sys
from pathlib import Path

import cv2

from pipeline.deidentify.mask import expand_box

ROOT = Path(__file__).resolve().parents[2]
TOOL_DIR = ROOT / "evaluation" / "deidentify"
DATA = ROOT / "local_storage" / "evaluation" / "deidentify"
WORK = DATA / "work"
SERVICE_COMMIT = "8a6fd63"  # D-448

# 데이터 → (영상 폴더, 채점할 라벨 수). 라벨 수로 정답을 끝까지 준비했는지 본다
DATASETS = {
    "chokepoint": (WORK / "chokepoint" / "videos", 72287),  # D-394로 4개를 뺀 수
    "agh": (DATA / "agh" / "videos", 10286),  # 0이 아닌 라벨
}
# 크기 구간 경계, 원본 px (D-397)
BINS = {"chokepoint": [20, 30, 40], "agh": [20, 25, 30]}
SIZE_NAME = {"chokepoint": "eye", "agh": "height"}
KPI_LIMIT = 5.0


def fail(message: str):
    sys.exit(f"멈춤: {message}")


def git(*args) -> str:
    result = subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, text=True)
    if result.returncode != 0:
        fail(f"git {' '.join(args)}: {result.stderr.strip()}")
    return result.stdout


def check_commits() -> str:
    """서비스 코드가 SERVICE_COMMIT이고(D-418, D-448) 측정 도구가 커밋된 상태인지 본다. 도구 커밋을 돌려준다."""
    if subprocess.run(["git", "-C", str(ROOT), "diff", "--quiet", SERVICE_COMMIT, "--", "pipeline/"]).returncode != 0 \
            or git("status", "--porcelain", "--", "pipeline/").strip():
        fail(f"pipeline/이 {SERVICE_COMMIT}과 다르거나 커밋하지 않은 변경이 있습니다")
    results = "evaluation/deidentify/results/"
    dirty = [l for l in git("status", "--porcelain", "--", "evaluation/deidentify/").splitlines()
             if not l[3:].startswith(results)]
    if dirty:
        fail("evaluation/deidentify/에 커밋하지 않은 변경이 있습니다. 보고서의 도구 커밋이 실제 코드와 달라집니다:\n"
             + "\n".join(dirty))
    return git("rev-parse", "--short=7", "HEAD").strip()


def load_masks(dataset: str, video: str) -> list:
    """영상 하나의 가릴 박스를 프레임 순서대로, expand_box로 키워 돌려준다."""
    path = WORK / dataset / "out" / Path(video).stem / "mask_boxes.jsonl"
    if not path.exists():
        fail(f"{path}가 없습니다. run.py로 먼저 돌려 주세요")
    frames = []
    with open(path) as f:
        for line in f:
            frames.append([expand_box(d["bbox"]) for d in json.loads(line)["dets"]])
    if dataset == "chokepoint":  # 이름의 구간 S-E와 프레임 수가 맞는지 본다
        start, end = (int(x) for x in Path(video).stem.rsplit("_", 1)[1].split("-"))
        if len(frames) != end - start + 1:
            fail(f"{path}: 구간은 {end - start + 1}장인데 {len(frames)}줄입니다")
    return frames


def covered(point, boxes) -> bool:
    x, y = point
    return any(b[0] <= x < b[2] and b[1] <= y < b[3] for b in boxes)


def target_points(label) -> list:
    """가려져야 하는 점들. 얼굴은 두 눈, 번호판은 네 점 박스의 중심."""
    if "left_eye" in label:
        return [label["left_eye"], label["right_eye"]]
    xs, ys = [p[0] for p in label["points"]], [p[1] for p in label["points"]]
    return [((min(xs) + max(xs)) / 2, (min(ys) + max(ys)) / 2)]


def score_dataset(dataset: str) -> list:
    """라벨마다 (라벨, 가려졌는지, 그 프레임의 키운 박스들)를 돌려준다."""
    gt_dir = WORK / dataset / "gt"
    results, masks_cache = [], {}
    for gt_path in sorted(gt_dir.glob("*.jsonl")):
        with open(gt_path) as f:
            labels = [json.loads(line) for line in f]
        for label in labels:
            video = label["video"]
            if video not in masks_cache:
                masks_cache.clear()  # 정답 파일은 영상 순서대로라 하나만 들고 있으면 된다
                masks_cache[video] = load_masks(dataset, video)
            frames = masks_cache[video]
            if label["frame"] >= len(frames):
                fail(f"{video}: 정답 프레임 {label['frame']}이 가릴 박스 파일({len(frames)}줄) 밖입니다")
            boxes = frames[label["frame"]]
            ok = all(covered(p, boxes) for p in target_points(label))
            results.append((label, ok, boxes))
    expected = DATASETS[dataset][1]
    if len(results) != expected:
        fail(f"{dataset} 라벨이 {len(results)}개입니다. {expected}개여야 합니다. prep.py를 끝까지 돌렸는지 확인해 주세요")
    return results


def rate(rows) -> str:
    missed = sum(1 for _, ok, _ in rows if not ok)
    n = len(rows)
    videos = len({label["seq"] for label, _, _ in rows})
    pct = 100 * missed / n if n else 0.0
    return f"{missed:,} / {n:,} = {pct:.2f}%, 서로 다른 영상 {videos}개", pct


def bin_names(edges: list) -> list:
    return [f"{edges[0]}px 미만"] + [f"{a}~{b}px" for a, b in zip(edges, edges[1:])] + [f"{edges[-1]}px 이상"]


def bin_name(value: float, edges: list) -> str:
    return bin_names(edges)[sum(1 for edge in edges if value >= edge)]


def bin_table(rows, key, names: list) -> list:
    lines = ["| 구간 | 누락 / 라벨 |", "|---|---|"]
    for name in names:
        part = [r for r in rows if key(r[0]) == name]
        lines.append(f"| {name} | {rate(part)[0] if part else '라벨 없음'} |")
    return lines


def write_report(path: Path, face, plate, service, tool, today, reference: bool):
    both = face + plate
    total, pct = rate(both)
    lines = ["# 비식별화 누락률 (KPI 1)", ""]
    if reference:
        lines += ["> **결과를 보고 고친 값(참고)이다. KPI 판정(5% 이하)에 쓰지 않는다** (D-396).", ""]
    lines += [
        "## 결과",
        "",
        f"- **얼굴·번호판 합산: {total}** → 5% 이하 {'충족' if pct <= KPI_LIMIT else '미충족'}",
        f"- 얼굴 (ChokePoint): {rate(face)[0]}",
        f"- 번호판 (AGH): {rate(plate)[0]}",
        "- 신뢰 상한은 붙이지 않는다 (D-349).",
        "",
        "## 조건별 결과 (D-397)",
        "",
        "### 얼굴: 두 눈 사이 거리 (원본 px)",
        "",
    ]
    lines += bin_table(face, lambda l: bin_name(l["size"], BINS["chokepoint"]), bin_names(BINS["chokepoint"]))
    lines += ["", "### 번호판: 네 점 박스 높이 (원본 px)", ""]
    lines += bin_table(plate, lambda l: bin_name(l["size"], BINS["agh"]), bin_names(BINS["agh"]))
    lines += [
        "",
        "## 고정한 조건 (9.7, 9.10)",
        "",
        f"- 서비스 커밋 {service} (`pipeline/`, D-418, D-448), 도구 커밋 {tool}, 채점 날짜 {today}",
        "- 영상은 CPU(`cv2`)로 읽는다. 서비스의 AWS 모드는 NVDEC으로 읽어 픽셀이 조금 다를 수 있다 (D-448).",
        "- 판정: 가릴 박스를 서비스의 `expand_box`(사방 10%)로 키운 범위로 본다. 얼굴은 두 눈이 모두, 번호판은 네 점 박스의 중심이 "
        "그 안(`x1 ≤ x < x2`)이면 가려진 것이다. 박스의 클래스는 따지지 않는다 (D-88, D-372, D-401).",
        "- 영상 하나를 후보 하나로 보고 분석 크롭을 화면 전체로 둔다. 서비스의 크롭 확대 효과가 빠져 서비스보다 보수적이다 (D-390).",
        "- 사람 추적(채널 A YOLO)을 내내 켠다. 서비스는 움직임이 있을 때만 켜므로 사람 전체 가리기가 서비스보다 자주 작동해 "
        "누락률이 조금 낮게 나올 수 있다 (D-395).",
        "- ChokePoint는 jpg 번호가 이어지는 구간마다 무손실 영상으로 바꿔 넣었고(D-392), 사람 추적에는 640×480으로 줄여 넣었다 (D-393).",
        "- ChokePoint 라벨 72,291개 중 4개를 뺐다: 두 눈이 모두 화면 밖 2개, 눈이 하나만 있음 2개 (D-394).",
        "- 조정용·평가용을 나누지 않고 정해 둔 커밋으로 한 번 잰 값이다 (D-396).",
        "",
        "## 한계",
        "",
        "- **라벨된 인물 기준이다.** ChokePoint는 프레임마다 등록 인물 1명만 라벨되어, 함께 찍힌 다른 사람의 누락은 세지 못한다 (D-372).",
        "- 가림은 두 데이터 모두 라벨이 없어 나누지 않았다. 평가 데이터에 야간 영상이 없어 야간 성능은 재지 않았다 "
        "(AGH 22개 모두 주간, ChokePoint는 출입문 카메라) (D-397).",
        "",
    ]
    path.write_text("\n".join(lines))


def write_missed(path: Path, rows):
    with open(path, "w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["dataset", "seq", "frame", "id", "size"])
        for label, ok, _ in rows:
            if not ok:
                name = SIZE_NAME[label["dataset"]]
                writer.writerow([label["dataset"], label["seq"], label["src_frame"], label.get("id", ""),
                                 f"{name}={label['size']:.1f}"])


def capture_targets(rows) -> dict:
    """놓친 프레임이 이어지는 묶음마다 첫 장. 영상 → {프레임: [(라벨, 박스)]}."""
    targets, last = {}, {}
    for label, ok, boxes in rows:
        key = (label["video"], label.get("id"))
        if not ok and last.get(key) != label["frame"] - 1:
            targets.setdefault(label["video"], {}).setdefault(label["frame"], []).append((label, boxes))
        if not ok:
            last[key] = label["frame"]
    return targets


def write_captures(out_dir: Path, dataset: str, targets: dict) -> int:
    """정답 점(빨강)과 키운 박스(초록)를 그려 저장한다. 영상은 앞에서부터 읽어 프레임 번호가 어긋나지 않게 한다."""
    out_dir.mkdir(parents=True, exist_ok=True)
    count = 0
    for video, frames in targets.items():
        cap = cv2.VideoCapture(str(DATASETS[dataset][0] / video))
        if not cap.isOpened():
            fail(f"영상을 열 수 없습니다: {video}")
        index, last = 0, max(frames)
        while index <= last:
            ok, image = cap.read()
            if not ok:
                fail(f"{video}: 프레임 {index}을 읽을 수 없습니다")
            for label, boxes in frames.get(index, []):
                for b in boxes:
                    cv2.rectangle(image, (int(b[0]), int(b[1])), (int(b[2]) - 1, int(b[3]) - 1), (0, 200, 0), 1)
                for p in target_points(label):
                    cv2.circle(image, (int(p[0]), int(p[1])), 3, (0, 0, 255), -1)
                suffix = f"_{label['id']}" if "id" in label else ""
                cv2.imwrite(str(out_dir / f"{label['seq']}_{label['src_frame']}{suffix}.png"), image)
                count += 1
            index += 1
        cap.release()
    return count


def main():
    args = sys.argv[1:]
    if args not in ([], ["--reference"]):
        fail(__doc__)
    reference = args == ["--reference"]
    tool = check_commits()

    face = score_dataset("chokepoint")
    plate = score_dataset("agh")

    today = datetime.date.today().isoformat()
    name = f"{today}_{tool}"
    out = TOOL_DIR / "results" / name
    if out.exists():
        fail(f"{out}가 이미 있습니다. 지우거나 옮긴 뒤 다시 돌려 주세요")
    out.mkdir(parents=True)
    write_report(out / "report.md", face, plate, SERVICE_COMMIT, tool, today, reference)
    write_missed(out / "missed.csv", face + plate)

    captures = DATA / "captures" / name
    count = sum(write_captures(captures / d, d, capture_targets(rows))
                for d, rows in (("chokepoint", face), ("agh", plate)))
    print(f"합산 {rate(face + plate)[0]}")
    print(f"결과 {out.relative_to(ROOT)}, 실패 캡처 {count}장 → {captures.relative_to(ROOT)} (커밋하지 않음)")


if __name__ == "__main__":
    main()
