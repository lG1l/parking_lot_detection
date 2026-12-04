"""비사고 클립의 입력 JSON을 같은 묶음(방향/자리)의 사고 입력을 빌려 만든다.

규칙
    묶음 안의 사고 입력이 골고루 빌려진다 (가장 많이 빌려진 것과 가장 적게 빌려진 것의 차이가 1 이하).
    그 조건 안에서 주차 차량의 라벨 bbox가 많이 겹치는 것끼리 짝짓는다 (겹침 합이 가장 큰 짝짓기).
    옮기는 것: 차량 bbox, 파손 부위 bbox, 바닥 네 점. 두 차량 라벨 bbox의 위치·크기 차이만큼 옮기고 늘린다.
    그대로 가져오는 것: 파손이 보임/안 보임, 설명 글, 정면 변, 파손 변.
    사고 쪽 기준 차는 입력의 차량 bbox와 가장 많이 겹치는 라벨의 차다.
    비사고 쪽 차는 non_accident_slots.csv의 pick_id가 가리키는 라벨의 차다.

읽는 것
    local_storage/evaluation/accident/<방향>/<자리>/labels/<클립>.txt
    local_storage/evaluation/non_accident/<방향>/<자리>/labels/<클립>.txt
    local_storage/evaluation/non_accident/non_accident_slots.csv
    evaluation/kaggle/kaggle_inputs/<사고 클립>.json
쓰는 것
    evaluation/kaggle/kaggle_non_accident_inputs/<비사고 클립>.json
    evaluation/kaggle/kaggle_non_accident_inputs/빌린_입력.csv (clip, dir, slot, donor, iou)

실행 (pipeline/ 폴더에서):
    uv run python ../evaluation/kaggle/make_non_accident_inputs.py
"""

import csv
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path

import numpy as np
from scipy.optimize import linear_sum_assignment

ROOT = Path(__file__).resolve().parents[2]
CLIPS_DIR = ROOT / "local_storage" / "evaluation"
ACCIDENT_INPUTS = ROOT / "evaluation" / "kaggle" / "kaggle_inputs"
OUT_DIR = ROOT / "evaluation" / "kaggle" / "kaggle_non_accident_inputs"
MAP_NAME = "빌린_입력.csv"

# Kaggle 클립의 화면 크기. 832개가 모두 같다
WIDTH, HEIGHT = 1920, 1080
# 짝짓기에서 못 쓰는 칸에 넣는 값. 겹침(0~1)의 합보다 훨씬 크다
FORBIDDEN = 1e6

Box = tuple[int, int, int, int]


def read_cars(label_path: Path) -> dict[int, Box]:
    """라벨 파일의 `car,번호,x1,y1,x2,y2` 줄을 {번호: bbox}로 읽는다."""
    cars: dict[int, Box] = {}
    for line in label_path.read_text().splitlines():
        parts = line.strip().split(",")
        if parts[0] == "car":
            cars[int(parts[1])] = (int(parts[2]), int(parts[3]), int(parts[4]), int(parts[5]))
    return cars


def iou(a: Box, b: Box) -> float:
    """두 bbox가 겹치는 넓이 / 합친 넓이."""
    w = min(a[2], b[2]) - max(a[0], b[0])
    h = min(a[3], b[3]) - max(a[1], b[1])
    if w <= 0 or h <= 0:
        return 0.0
    inter = w * h
    return inter / ((a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter)


def assign_evenly(overlap: np.ndarray) -> list[int]:
    """행(비사고 클립)마다 열(사고 입력) 하나를 고른다. 열마다 고른 횟수의 차이가 1 이하다.

    열마다 '꼭 채울 자리'를 몫만큼, '남는 자리'를 하나씩 둔다. 남는 자리는 나머지 수만큼만 쓰이도록
    가짜 행이 나머지 남는 자리를 가져간다. 겹침의 합이 가장 큰 짝짓기를 헝가리안 알고리즘으로 찾는다.
    """
    rows, cols = overlap.shape
    base = rows // cols
    slots = [c for c in range(cols) for _ in range(base)] + list(range(cols))
    must = base * cols
    cost = np.zeros((len(slots), len(slots)))
    cost[:rows] = -overlap[:, slots]
    # 가짜 행은 남는 자리만 가져갈 수 있다
    cost[rows:, :must] = FORBIDDEN
    row_ids, slot_ids = linear_sum_assignment(cost)
    picked = dict(zip(row_ids, slot_ids, strict=True))
    return [slots[picked[r]] for r in range(rows)]


def move_point(x: float, y: float, src: Box, dst: Box) -> tuple[int, int]:
    """src 상자 기준의 점을 dst 상자 기준으로 옮기고 늘린 뒤 화면 안으로 자른다."""
    scale_x = (dst[2] - dst[0]) / (src[2] - src[0])
    scale_y = (dst[3] - dst[1]) / (src[3] - src[1])
    new_x = round(dst[0] + (x - src[0]) * scale_x)
    new_y = round(dst[1] + (y - src[1]) * scale_y)
    return min(max(new_x, 0), WIDTH), min(max(new_y, 0), HEIGHT)


def move_box(box: list[int], src: Box, dst: Box) -> list[int]:
    x1, y1 = move_point(box[0], box[1], src, dst)
    x2, y2 = move_point(box[2], box[3], src, dst)
    return [x1, y1, x2, y2]


def borrow(donor: dict, src: Box, dst: Box) -> dict:
    """사고 입력 하나를 비사고 클립의 차 위치로 옮긴 새 입력."""
    damage = donor["damage"]
    moved = {
        **damage,
        "damage_bbox": move_box(damage["damage_bbox"], src, dst),
        "floor_corners": [list(move_point(x, y, src, dst)) for x, y in damage["floor_corners"]],
    }
    return {"vehicle": {"bbox": move_box(donor["vehicle"]["bbox"], src, dst)}, "damage": moved}


def load_donors(direction: str, slot: str) -> list[tuple[str, dict, Box]]:
    """묶음의 사고 입력 목록: (클립 이름, 입력, 입력의 차와 가장 많이 겹치는 라벨 bbox)."""
    donors = []
    for label_path in sorted((CLIPS_DIR / "accident" / direction / slot / "labels").glob("*.txt")):
        data = json.loads((ACCIDENT_INPUTS / f"{label_path.stem}.json").read_text())
        vehicle = tuple(data["vehicle"]["bbox"])
        car = max(read_cars(label_path).values(), key=lambda box: iou(box, vehicle))
        donors.append((label_path.stem, data, car))
    return donors


def main() -> int:
    with open(CLIPS_DIR / "non_accident" / "non_accident_slots.csv", encoding="utf-8") as f:
        slot_rows = list(csv.DictReader(f))
    groups: dict[tuple[str, str], list[dict]] = defaultdict(list)
    for row in slot_rows:
        groups[(row["dir"], row["slot"])].append(row)

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    map_rows = []
    for (direction, slot), rows in sorted(groups.items()):
        rows.sort(key=lambda r: r["name"])
        donors = load_donors(direction, slot)
        labels_dir = CLIPS_DIR / "non_accident" / direction / slot / "labels"
        cars = [read_cars(labels_dir / f"{r['name']}.txt")[int(r["pick_id"])] for r in rows]
        overlap = np.array([[iou(car, donor[2]) for donor in donors] for car in cars])
        picks = assign_evenly(overlap)
        for row, car, pick in zip(rows, cars, picks, strict=True):
            donor_name, donor, donor_car = donors[pick]
            out_path = OUT_DIR / f"{row['name']}.json"
            out_path.write_text(
                json.dumps(borrow(donor, donor_car, car), ensure_ascii=False, indent=2) + "\n",
                encoding="utf-8",
            )
            map_rows.append(
                {
                    "clip": row["name"],
                    "dir": direction,
                    "slot": slot,
                    "donor": donor_name,
                    "iou": f"{overlap[rows.index(row), pick]:.3f}",
                }
            )
        counts = Counter(picks)
        used = [counts.get(i, 0) for i in range(len(donors))]
        print(
            f"{direction}/{slot}: 비사고 {len(rows)} · 사고 입력 {len(donors)}"
            f" · 빌려진 횟수 {min(used)}~{max(used)}"
        )

    with open(OUT_DIR / MAP_NAME, "w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=["clip", "dir", "slot", "donor", "iou"])
        writer.writeheader()
        writer.writerows(map_rows)
    print(f"입력 {len(map_rows)}개 → {OUT_DIR}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
