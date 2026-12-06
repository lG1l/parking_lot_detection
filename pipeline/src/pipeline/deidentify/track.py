"""탐지가 끊긴 프레임을 메워 "가릴 박스 파일" mask_boxes.jsonl을 쓴다 (D-350).

탐지 파일(deid_boxes.jsonl)은 프레임마다 따로 찾은 박스라, 얼굴·번호판이 한두 장씩 빠진다.
탐지는 10fps로만 해서, 그 사이 프레임의 줄에는 박스가 아예 없다 ("dets": null, D-440).
저자 코드(tracker/offline_tracker.py)의 track_video를 그대로 불러, 박스를 앞·뒤 두 방향으로
잇고 짧은 틈은 보간, 끝은 조금 연장한다. 저자 코드는 고치지 않는다.

추적기가 사이 프레임을 채우지 못한 탐지 박스는, 그 박스를 사이 프레임에 같은 자리로 둔다 (대비책, D-440).
한 장만 잡힌 박스나 연장 자격이 없는 짧은 트랙의 끝이 탐지한 프레임 한 장에서만 가려지지 않게 한다.

틈을 메운 뒤에도 얼굴이 가려지지 않는 사람은, 사람 트랙(2_tracks/tracks.jsonl)의 사람 박스 전체를
그 프레임의 가릴 박스로 더한다. 얼굴이 다시 잡힌 프레임부터는 더하지 않는다.

박스를 더하기만 한다. 탐지 파일에 있던 박스는 하나도 빠지지 않는다.
출력 형식은 탐지 파일과 같아서 8-다(mask.py)에 탐지 파일 대신 이 파일을 주면 된다.
오래 안 잡힌 구간은 메우지 못한다 (차 박스를 따라가며 메우는 방법은 써 보고 뺐다, D-350).

실행 (pipeline/ 폴더에서):
    uv run python -m pipeline.deidentify.track
        <영상> <모델 폴더> <deid_boxes.jsonl> <출력 파일> <tracks.jsonl>
"""

import json
import os
import sys
from bisect import bisect_left

from pipeline.candidates.s1_base.preview import video_size
from pipeline.deidentify.clips import ClipError, video_fps
from pipeline.deidentify.detect import (
    LARGE_BOX_PX,
    LARGE_THRESHOLDS,
    THRESHOLDS,
    Det,
    DetectError,
)

# 저자 코드의 클래스 번호 ↔ 탐지 파일의 이름
_CATEGORY = {"face": 0, "plate": 1}
_CLS_NAME = {0: "face", 1: "plate"}
_TRACKER_DIR = "tracker"
_TRACKER_SCRIPT = "offline_tracker.py"

# 사람 박스는 분석 프레임(초당 10장)에서만 나온다. 클립 프레임의 박스는 앞·뒤 박스를 이어서 구하는데,
# 앞·뒤가 이 시간보다 멀면 잇지 않는다 (저자 추적기가 얼굴·번호판 틈을 메우는 한도와 같은 값)
PERSON_MAX_GAP_SEC = 0.5
# 저자 추적기를 보수적으로 쓰는 값 (D-420. 저자 기본값은 IoU 0.1 또는 중심 거리, 크기 3배)
TRACK_MIN_IOU = 0.3  # 예상 박스와 IoU가 이 값 이상일 때만 잇는다
TRACK_MAX_AREA_RATIO = 1.5  # 넓이 차이가 이 배수 이하일 때만 잇는다
# 탐지가 이 장수 이상인 트랙만 끝을 연장한다. 탐지가 10fps라 2장이 약 0.1~0.2초다 (D-441. 30fps 때는 5장)
TRACK_MIN_EXTRAPOLATE = 2
# 얼굴 대신 사람 전체를 가리는 박스의 클래스 이름과 "어떻게 얻었나" 값
PERSON_CLS = "person"
PERSON_KIND = "fallback"
# 추적기가 채우지 못한 사이 프레임에 탐지 박스를 같은 자리로 둔 박스의 "어떻게 얻었나" 값 (D-440)
HELD_KIND = "held"

Box = list[float]  # [x1, y1, x2, y2] 원본 좌표
# 탐지 파일의 한 줄 (프레임 시각, 박스 목록). 탐지하지 않은 프레임은 박스 목록이 None이다 (D-440)
Row = tuple[float, list[Det] | None]
PersonTrack = list[tuple[float, Box]]  # 사람 트랙 한 개: 시각 순서의 (시각, 박스)


class TrackError(Exception):
    """입력 파일이 없을 때."""


def load_rows(boxes_path: str) -> list[Row]:
    """탐지 파일을 시각 순서의 (프레임 시각, 박스 목록) 목록으로 읽는다.

    탐지하지 않은 프레임("dets": null)은 박스 목록을 None으로 둔다. 빈 목록(탐지했는데 없었다)과 다르다.
    """
    if not os.path.isfile(boxes_path):
        raise TrackError(f"탐지 파일이 없습니다: {boxes_path}")
    with open(boxes_path) as boxes_file:
        rows = [json.loads(line) for line in boxes_file]
    # 시각으로만 줄을 세운다 (None과 목록은 서로 견줄 수 없다)
    return sorted(((row["t"], row["dets"]) for row in rows), key=lambda row: row[0])


def split_runs(rows: list[Row], fps: float) -> list[list[Row]]:
    """프레임이 빠짐없이 이어지는 묶음으로 나눈다.

    탐지 파일에는 후보 여러 개의 프레임이 함께 들어 있다. 서로 떨어진 후보를 한 줄로 이으면
    추적기가 앞 후보의 박스를 뒤 후보까지 끌고 가므로, 프레임 간격이 벌어진 곳에서 끊는다.
    """
    runs: list[list[Row]] = []
    for row in rows:
        # 간격이 프레임 한 장 반보다 크면 사이에 빠진 프레임이 있다
        if runs and row[0] - runs[-1][-1][0] <= 1.5 / fps:
            runs[-1].append(row)
        else:
            runs.append([row])
    return runs


def to_det(cls: str, box: Box, kind: str, size: tuple[int, int]) -> Det | None:
    """박스를 화면 안으로 자르고 정수로 맞춰 파일에 쓸 모양으로 만든다. 넓이가 없으면 None."""
    width, height = size
    x1, y1 = max(round(box[0]), 0), max(round(box[1]), 0)
    x2, y2 = min(round(box[2]), width), min(round(box[3]), height)
    if x2 <= x1 or y2 <= y1:
        return None
    return {"cls": cls, "bbox": [x1, y1, x2, y2], "kind": kind}


def load_person_tracks(tracks_path: str) -> list[PersonTrack]:
    """트랙 결과 파일(04장 4.8)에서 사람으로 잡힌 줄만 트랙별로 읽는다.

    트랙의 클래스(D-269)가 아니라 줄마다의 클래스로 본다. 차 트랙에 사람 줄이 섞이는 일이 있고
    (차에서 내린 사람), 그 사람을 빠뜨리는 것보다 한두 장 더 가리는 쪽이 낫다.
    """
    if not os.path.isfile(tracks_path):
        raise TrackError(f"트랙 결과 파일이 없습니다: {tracks_path}")
    by_id: dict[int, PersonTrack] = {}
    with open(tracks_path) as tracks_file:
        for line in tracks_file:
            row = json.loads(line)
            if row.get("cls") == PERSON_CLS:
                by_id.setdefault(row["track_id"], []).append((row["t"], row["bbox"]))
    return [sorted(points, key=lambda point: point[0]) for points in by_id.values()]


def person_boxes_at(tracks: list[PersonTrack], time_sec: float) -> list[Box]:
    """이 시각에 화면에 있는 사람 박스들. 트랙의 앞·뒤 박스를 시간 비율대로 이어서 구한다.

    트랙의 처음보다 앞이거나 끝보다 뒤면 박스가 없다. 앞·뒤 박스가 너무 멀어도 없다.
    """
    boxes = []
    for track in tracks:
        times = [t for t, _ in track]
        if not times[0] <= time_sec <= times[-1]:
            continue
        after = bisect_left(times, time_sec)
        if times[after] == time_sec:
            boxes.append(list(track[after][1]))
            continue
        (t1, box1), (t2, box2) = track[after - 1], track[after]
        if t2 - t1 > PERSON_MAX_GAP_SEC:
            continue
        ratio = (time_sec - t1) / (t2 - t1)
        boxes.append([a + (b - a) * ratio for a, b in zip(box1, box2, strict=True)])
    return boxes


def faceless_people(people: list[Box], dets: list[Det]) -> list[Box]:
    """가릴 얼굴 박스가 안에 하나도 없는 사람 박스만 고른다.

    얼굴 박스는 탐지·틈 보간·끝 연장을 가리지 않는다. 얼굴 박스의 가운데가 사람 박스 안에 있으면
    그 사람의 얼굴은 가려진 것으로 본다. 프레임마다 따로 보므로 얼굴이 다시 잡힌 프레임부터는 빠진다.
    """
    centers = [
        ((det["bbox"][0] + det["bbox"][2]) / 2, (det["bbox"][1] + det["bbox"][3]) / 2)
        for det in dets
        if det["cls"] == "face"
    ]
    return [
        box
        for box in people
        if not any(box[0] <= x <= box[2] and box[1] <= y <= box[3] for x, y in centers)
    ]


def _iou(a: Box, b: Box) -> float:
    """두 박스가 겹친 넓이 ÷ 합친 넓이 (0~1)."""
    overlap = max(0, min(a[2], b[2]) - max(a[0], b[0])) * max(0, min(a[3], b[3]) - max(a[1], b[1]))
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - overlap
    return overlap / union if union > 0 else 0.0


def _is_covered(det: Det, masked: list[Det]) -> bool:
    """이 프레임의 추적기 박스 가운데 같은 종류이고 탐지 박스와 "같은 것"인 박스가 있는가.

    "같은 것"의 기준은 추적기가 박스를 잇는 기준(TRACK_MIN_IOU)을 그대로 쓴다.
    종류가 다른 박스는 덮은 것으로 보지 않는다 (얼굴 박스가 번호판 자리에 있어도 번호판은 덮이지 않았다).
    """
    return any(
        other["cls"] == det["cls"] and _iou(other["bbox"], det["bbox"]) >= TRACK_MIN_IOU
        for other in masked
    )


def held_boxes(run: list[Row], masked: list[list[Det]]) -> list[list[Det]]:
    """추적기가 채우지 못한 사이 프레임에, 탐지 박스를 같은 자리로 둔 박스를 프레임마다 돌려준다 (D-440).

    run은 이어진 프레임 한 묶음이고 masked는 그 프레임들의 추적기 결과다.
    탐지 박스마다 앞쪽·뒤쪽 사이 프레임(가장 가까운 탐지한 프레임 전까지)을 따로, 프레임마다 따로 본다.
    탐지한 프레임과 묶음 밖으로는 나가지 않는다.
    """
    held: list[list[Det]] = [[] for _ in run]
    for i, (_, dets) in enumerate(run):
        for det in dets or []:
            for step in (-1, 1):
                j = i + step
                # 탐지하지 않은 프레임이 이어지는 동안만 간다
                while 0 <= j < len(run) and run[j][1] is None:
                    if not _is_covered(det, masked[j]):
                        held[j].append(
                            {"cls": det["cls"], "bbox": list(det["bbox"]), "kind": HELD_KIND}
                        )
                    j += step
    return held


def load_tracker(model_dir: str):
    """저자 추적 코드(offline_tracker 모듈)를 불러온다.

    모델이 없는 곳(CI)에서도 이 파일의 다른 함수를 쓸 수 있게 이 함수 안에서만 불러온다.
    """
    tracker_dir = os.path.join(model_dir, _TRACKER_DIR)
    if not os.path.isfile(os.path.join(tracker_dir, _TRACKER_SCRIPT)):
        raise TrackError(
            f"모델 폴더에 {_TRACKER_DIR}/{_TRACKER_SCRIPT} 파일이 없습니다: {model_dir}"
        )
    sys.path.insert(0, tracker_dir)
    import offline_tracker

    return offline_tracker


def tracker_detections(run: list[Row]) -> dict[int, list[tuple]]:
    """묶음 한 개의 박스를 저자 추적기가 받는 모양으로 바꾼다: {프레임 순서: [(종류, 점수, 박스)]}.

    탐지하지 않은 프레임은 "박스 없음"으로 넣는다. 추적기는 프레임 순서와 개수만 보므로,
    사이 프레임을 빼지 않고 넣어야 틈 0.5초·연장 0.25초가 원본 프레임 기준 그대로 계산된다.
    """
    return {
        i: [(_CATEGORY[det["cls"]], det["conf"], det["bbox"]) for det in dets or []]
        for i, (_, dets) in enumerate(run)
    }


def tracker_inputs(run: list[Row], tracker):
    """묶음 한 개를 저자 추적기가 받는 모양으로 바꾼다: (상수 묶음, 프레임별 박스).

    임계값은 우리 탐지 임계값(D-346, D-420)을 주고, 잇는 조건은 보수적으로 바꿨다(D-420).
    나머지 상수(틈 0.5초, 연장 0.25초 등)는 저자 기본값이다.
    탐지 파일에는 가리는 박스만 있다. 잇기 하한도 임계값과 같게 줘서 더 낮은 박스를 이어 붙이지 않는다.
    """
    thresholds = {_CATEGORY[name]: value for name, value in THRESHOLDS.items()}
    params = tracker.TrackerParams(
        thresholds=thresholds,
        confirm=dict(thresholds),
        floors=dict(thresholds),
        large_px=LARGE_BOX_PX,
        # 큰 박스는 탐지 파일에서 이미 클래스별 점수로 걸렀다. 추적기 값은 하나라 작은 쪽(번호판 0.3)을 준다
        large_confirm=min(LARGE_THRESHOLDS.values()),
        # 오탐 박스에 트랙이 옮겨 붙어 모자이크가 튀지 않게 보수적으로 잇는다 (D-420)
        min_iou=TRACK_MIN_IOU,
        center_gate=-1.0,  # 중심 거리로는 잇지 않는다 (거리는 0 이상이라 -1이면 꺼진다)
        max_area_ratio=TRACK_MAX_AREA_RATIO,
        inflate=0.0,  # 끝을 연장할 때 박스를 키우지 않는다
        min_extrapolate=TRACK_MIN_EXTRAPOLATE,
    )
    return params, tracker_detections(run)


def track_run(run: list[Row], size: tuple[int, int], fps: float, tracker) -> list[list[tuple]]:
    """이어진 프레임 한 묶음을 저자 추적기에 넣어 프레임마다 (종류, 박스, 어떻게 얻었나)를 받는다.

    "어떻게 얻었나"는 detected(그 프레임에서 탐지) · interpolated(틈 보간) · extrapolated(끝 연장)다.
    """
    params, detections = tracker_inputs(run, tracker)
    masks, _, _ = tracker.track_video(detections, len(run), size[0], size[1], fps, params)
    return [
        [
            (_CLS_NAME[category], [float(v) for v in box], kind)
            for category, box, kind, _ in masks[i]
        ]
        for i in range(len(run))
    ]


def run_track(
    video_path: str, model_dir: str, boxes_path: str, out_path: str, tracks_path: str
) -> None:
    """탐지 파일의 모든 프레임에 대해 가릴 박스 파일을 쓴다.

    추적기가 채우지 못한 사이 프레임에는 탐지 박스를 같은 자리로 둔다 (held_boxes).
    그 뒤에도 얼굴 박스가 없는 사람은 그 프레임에서 사람 박스 전체를 가릴 박스로 더한다.
    """
    size = video_size(video_path)
    fps = video_fps(video_path)
    rows = load_rows(boxes_path)
    people = load_person_tracks(tracks_path)
    tracker = load_tracker(model_dir)

    counts = {"detected": 0, "interpolated": 0, "extrapolated": 0, HELD_KIND: 0, PERSON_KIND: 0}
    person_frames = 0  # 사람 전체를 가린 박스가 하나라도 있는 프레임 수
    os.makedirs(os.path.dirname(out_path) or ".", exist_ok=True)
    with open(out_path, "w") as out_file:
        for run in split_runs(rows, fps):
            tracked = track_run(run, size, fps, tracker)
            masked = [
                [det for cls, box, kind in frame if (det := to_det(cls, box, kind, size))]
                for frame in tracked
            ]
            held = held_boxes(run, masked)
            for (t, _), dets, kept in zip(run, masked, held, strict=True):
                # 같은 자리로 둔 얼굴 박스도 "얼굴이 가려졌다"로 보도록 사람 전체 가리기보다 먼저 더한다
                dets += kept
                whole = [
                    det
                    for box in faceless_people(person_boxes_at(people, t), dets)
                    if (det := to_det(PERSON_CLS, box, PERSON_KIND, size))
                ]
                person_frames += bool(whole)
                dets += whole
                for det in dets:
                    counts[det["kind"]] += 1
                out_file.write(json.dumps({"t": t, "dets": dets}) + "\n")
            print(f"{run[0][0]:g}~{run[-1][0]:g}초 · {len(run)}장")
    print(
        f"그 프레임에서 탐지 {counts['detected']} · 틈 보간 {counts['interpolated']} · "
        f"끝 연장 {counts['extrapolated']} · 그대로 둠 {counts[HELD_KIND]} · "
        f"사람 전체 {counts[PERSON_KIND]}"
        f"(프레임 {person_frames}장, 사람 트랙 {len(people)}개) → {out_path}"
    )


if __name__ == "__main__":
    if len(sys.argv) != 6:
        print(
            "사용법: python -m pipeline.deidentify.track"
            " <영상> <모델 폴더> <deid_boxes.jsonl> <출력 파일> <tracks.jsonl>"
        )
        sys.exit(2)
    try:
        run_track(*sys.argv[1:6])
    except (ClipError, DetectError, TrackError, FileNotFoundError) as e:
        print(f"오류: {e}")
        sys.exit(1)
