"""1단계 정지 장면: 영상의 첫 프레임에서 차량 탐지 목록과 가린 정지 장면 이미지를 만든다 (D-351, D-386).

출력 폴더에 파일 셋을 쓴다.
    detections.json  차량 탐지 목록 (04장 still_frames.detections 형식, 0건이면 [])
    0.jpg            얼굴·번호판을 흐린 첫 프레임
    0_check.jpg      확인용. 가리기 전 화면이다. local_storage/ 밖으로 내보내지 않는다 (불변 조건 3)

프레임을 겹치는 타일로 나눠 모델에 넣는다 (D-386). 차량은 프레임 전체 1회 + 640 타일,
얼굴·번호판은 정사각형 타일(1920×1080이면 1080×1080 두 장)이다. 코덱 검사(D-43)는 미뤘다.

실행 (pipeline/ 폴더에서):
    uv run python -m pipeline.still <영상> <YOLO 가중치> <비식별화 모델 폴더> <출력 폴더>
"""

import json
import os
import sys

import cv2
import numpy as np

from pipeline.deidentify.detect import (
    MODEL_INPUT_SIZE,
    Det,
    DetectError,
    check_model_dir,
    detect_frame,
    load_detector,
    merge_overlapping,
)
from pipeline.deidentify.mask import (
    blur_box,
    blur_sigma,
    expand_box,
    mask_frame,
    to_display_box,
)

# 정지 장면 차량 탐지 (01장 1.6, D-221, D-351). 모두 시작값이다
STILL_CLASS_NAMES = ("car", "motorcycle", "bus", "truck")
STILL_CONF = 0.25
STILL_YOLO_INPUT_SIZE = 640  # Ultralytics 기본값. 입력 JSON을 만든 도구와 같다 (9-2)
STILL_MERGE_IOU = 0.3  # 마스크 IoU가 이 이상이면 같은 차의 중복 탐지로 보고 합친다
# 타일 (01장 1.6, D-386). 멀리 있는 작은 차는 프레임 전체를 줄여 넣으면 빠지므로 잘라서도 넣는다
STILL_TILE_SIZE = (
    STILL_YOLO_INPUT_SIZE  # 정지 장면 차량 타일 크기. 타일이 줄지 않고 그대로 들어간다
)
TILE_MIN_OVERLAP = 0.2  # 타일 최소 겹침 (타일 한 변에 대한 비율)
TILE_EDGE_MARGIN_PX = 4  # 타일 가장자리 여유. 잘린 박스가 경계에서 1~2px 안쪽에 끝나는 일이 있다
# 마스크 겹침 비율 기준. 겹친 넓이 / 작은 마스크 넓이가 이 이상이면 한 대로 합친다.
# 타일에서 차의 일부만 잡힌 조각은 차 전체 마스크와 IoU가 낮아 IoU만으로는 두 대로 남는다
STILL_MERGE_OVERLAP_RATIO = 0.5

# 확인용 이미지에 그리는 색 (BGR). 얼굴·번호판은 8-나 확인용 영상과 같다
_VEHICLE_COLOR = (0, 255, 0)  # 차량 다각형 초록
_BOX_COLORS = {"face": (0, 0, 255), "plate": (0, 255, 255)}  # 얼굴 빨강, 번호판 노랑
_FILL_ALPHA = 0.25  # 다각형을 칠하는 진하기. 차가 비쳐 보여야 한다

# 탐지 하나 또는 합친 묶음 하나.
# {"mask": 참·거짓 그림(높이, 폭), "bbox": [x1, y1, x2, y2], "conf": 0.9, "cls": "car"}
Vehicle = dict
Rect = tuple[int, int, int, int]  # (x1, y1, x2, y2). x2·y2는 포함하지 않는다


class StillError(Exception):
    """영상을 못 열거나 YOLO 가중치 파일이 없을 때. 가린 정지 장면을 못 읽거나 못 쓸 때도 쓴다."""


def read_first_frame(video_path: str) -> np.ndarray:
    """영상의 첫 프레임 1장을 읽는다. 시크하지 않는다 (D-48)."""
    capture = cv2.VideoCapture(video_path)
    ok, image = capture.read()
    capture.release()
    if not ok:
        raise StillError(f"영상의 첫 프레임을 읽지 못했습니다: {video_path}")
    return image


def tile_starts(length: int, tile_size: int) -> list[int]:
    """한 변에 놓는 타일들의 시작 자리를 구한다 (D-386 나).

    타일 수는 이웃 타일의 겹침이 최소 겹침 이상이 되는 가장 작은 수다. 첫 타일은 0,
    마지막 타일은 반대쪽 끝에 맞추고 사이는 고르게 나눈다. 변이 타일보다 짧으면 [0]이다.
    예: 변 1920, 타일 640 → [0, 427, 853, 1280] (겹침 213).
    """
    if length <= tile_size:
        return [0]
    span = length - tile_size  # 마지막 타일의 시작 자리
    # 타일이 count개면 간격은 span / (count - 1)이고 겹침은 타일 크기 - 간격이다
    count = 2
    while span > (count - 1) * tile_size * (1 - TILE_MIN_OVERLAP):
        count += 1
    # round()는 .5를 짝수 쪽으로 보내므로 0.5를 더해 내림으로 반올림한다
    return [int(span * number / (count - 1) + 0.5) for number in range(count)]


def tile_rects(width: int, height: int, tile_size: int) -> list[Rect]:
    """프레임을 덮는 겹친 타일 사각형들을 위에서 아래로, 왼쪽에서 오른쪽으로 준다."""
    return [
        (x, y, min(x + tile_size, width), min(y + tile_size, height))
        for y in tile_starts(height, tile_size)
        for x in tile_starts(width, tile_size)
    ]


def is_cut_box(bbox: list[float], tile: Rect, width: int, height: int) -> bool:
    """타일 안 좌표의 박스가 타일의 안쪽 경계에 닿아 잘린 차인가 (D-386 다).

    안쪽 경계는 프레임 가장자리가 아닌 변이다. 그 너머에 화면이 더 있으므로 닿은 박스는
    차의 일부다. 온전한 차는 이웃 타일이나 전체 프레임 탐지에 있다.
    """
    x1, y1, x2, y2 = tile
    tile_w, tile_h = x2 - x1, y2 - y1
    return (
        (x1 > 0 and bbox[0] <= TILE_EDGE_MARGIN_PX)
        or (y1 > 0 and bbox[1] <= TILE_EDGE_MARGIN_PX)
        or (x2 < width and bbox[2] >= tile_w - TILE_EDGE_MARGIN_PX)
        or (y2 < height and bbox[3] >= tile_h - TILE_EDGE_MARGIN_PX)
    )


def to_frame(vehicle: Vehicle, tile: Rect, width: int, height: int) -> Vehicle:
    """타일에서 얻은 탐지의 마스크·박스를 프레임 좌표로 옮긴다."""
    x1, y1 = tile[:2]
    mask = np.zeros((height, width), dtype=bool)
    tile_h, tile_w = vehicle["mask"].shape  # 넣은 타일 크기다. 변이 짧으면 타일보다 작다
    mask[y1 : y1 + tile_h, x1 : x1 + tile_w] = vehicle["mask"]
    bx1, by1, bx2, by2 = vehicle["bbox"]
    return {**vehicle, "mask": mask, "bbox": [bx1 + x1, by1 + y1, bx2 + x1, by2 + y1]}


def open_yolo(weights_path: str):
    """YOLO11m-seg 가중치 파일을 연다."""
    # 파일이 없으면 Ultralytics가 이름을 보고 스스로 내려받으므로 먼저 막는다
    if not os.path.isfile(weights_path):
        raise StillError(f"YOLO 가중치 파일이 없습니다: {weights_path}")
    # 모델이 없는 곳(CI)에서도 이 파일의 다른 함수를 불러 쓸 수 있게 여기서 불러온다
    from ultralytics import YOLO

    return YOLO(weights_path)


def _open_model(weights_path: str, model=None):
    """(모델, 차량 네 종류의 클래스 번호, 장치)를 준다. model을 안 주면 가중치 파일을 연다."""
    import torch

    if model is None:
        model = open_yolo(weights_path)
    class_ids = [number for number, name in model.names.items() if name in STILL_CLASS_NAMES]
    if torch.cuda.is_available():
        device = "cuda:0"
    elif torch.backends.mps.is_available():
        device = "mps"
    else:
        device = "cpu"
    return model, class_ids, device


def _detect(model, class_ids: list[int], device: str, image: np.ndarray) -> list[Vehicle]:
    """그림 한 장(프레임 전체 또는 타일)을 모델에 한 번 넣는다. 마스크·박스는 그 그림의 좌표다."""
    result = model(
        image,
        conf=STILL_CONF,
        imgsz=STILL_YOLO_INPUT_SIZE,
        classes=class_ids,
        device=device,
        verbose=False,
        # 켜야 마스크가 넣은 그림 크기로 나와 그림과 픽셀 자리가 맞는다
        retina_masks=True,
    )[0]
    if result.masks is None:
        return []  # 탐지가 하나도 없으면 마스크 자체가 없다
    # masks.xy는 가장 큰 조각만 주므로 masks.data(그림 전체)를 쓴다 (06장 6.3)
    masks = result.masks.data.cpu().numpy() > 0.5
    boxes = result.boxes.xyxy.cpu().numpy()
    confs = result.boxes.conf.cpu().numpy()
    classes = result.boxes.cls.cpu().numpy().astype(int)
    return [
        {
            "mask": masks[i],
            "bbox": [float(v) for v in boxes[i]],
            "conf": float(confs[i]),
            "cls": model.names[classes[i]],
        }
        for i in range(len(boxes))
    ]


def detect_vehicles(weights_path: str, image: np.ndarray, model=None) -> list[Vehicle]:
    """프레임 전체 1회 + 겹친 타일로 차량 네 종류의 마스크·박스·신뢰도·종류를 얻는다 (D-386 가).

    전체 프레임은 타일보다 큰 차를, 타일은 멀리 있는 작은 차를 잡는다. 같은 차가 여러 번
    나오며, 합치는 것은 merge_duplicates가 한다. 모두 프레임 좌표로 돌려준다.
    """
    model, class_ids, device = _open_model(weights_path, model)
    vehicles = _detect(model, class_ids, device, image)
    height, width = image.shape[:2]
    if width <= STILL_TILE_SIZE and height <= STILL_TILE_SIZE:
        return vehicles  # 타일이 프레임 전체와 같다
    for tile in tile_rects(width, height, STILL_TILE_SIZE):
        x1, y1, x2, y2 = tile
        # 잘라 낸 조각은 메모리가 이어져 있지 않아 새로 이어 붙인 사본을 넣는다
        piece = np.ascontiguousarray(image[y1:y2, x1:x2])
        for vehicle in _detect(model, class_ids, device, piece):
            if not is_cut_box(vehicle["bbox"], tile, width, height):
                vehicles.append(to_frame(vehicle, tile, width, height))
    return vehicles


def _mask_iou(a: np.ndarray, b: np.ndarray) -> float:
    """두 마스크가 겹친 칸 수 / 합친 칸 수."""
    union = (a | b).sum()
    return float((a & b).sum() / union) if union else 0.0


def _mask_overlap_ratio(a: np.ndarray, b: np.ndarray) -> float:
    """두 마스크가 겹친 칸 수 / 둘 중 작은 마스크의 칸 수. 한쪽이 다른 쪽 안에 다 들어가면 1이다."""
    smaller = min(a.sum(), b.sum())
    return float((a & b).sum() / smaller) if smaller else 0.0


def _same_vehicle(a: np.ndarray, b: np.ndarray) -> bool:
    """두 마스크가 같은 차인가: IoU가 기준 이상이거나 겹침 비율이 기준 이상이다 (D-386 다)."""
    return (
        _mask_iou(a, b) >= STILL_MERGE_IOU or _mask_overlap_ratio(a, b) >= STILL_MERGE_OVERLAP_RATIO
    )


def merge_duplicates(vehicles: list[Vehicle]) -> list[Vehicle]:
    """같은 차의 중복 탐지를 한 대로 합친다 (06장 6.3 중복 합치기, D-351 9-3, D-386 다).

    신뢰도가 높은 탐지부터 보며, 이미 만든 묶음의 "합친 마스크"와 잰다. 마스크 IoU나
    겹침 비율이 기준 이상이면 그 묶음에 넣는다. 종류·conf는 신뢰도가 높은 쪽(묶음을 처음
    만든 탐지), bbox는 합집합이다. 박스 IoU는 쓰지 않는다. 박스만 겹친 옆 차가 합쳐지기 때문이다.
    """
    groups: list[Vehicle] = []
    for vehicle in sorted(vehicles, key=lambda v: -v["conf"]):
        for group in groups:
            if _same_vehicle(vehicle["mask"], group["mask"]):
                group["mask"] |= vehicle["mask"]
                a, b = group["bbox"], vehicle["bbox"]
                group["bbox"] = [min(a[0], b[0]), min(a[1], b[1]), max(a[2], b[2]), max(a[3], b[3])]
                break
        else:
            groups.append({**vehicle, "mask": vehicle["mask"].copy()})
    return groups


def hull_polygon(mask: np.ndarray) -> list[list[int]]:
    """조각 잇기: 마스크의 조각을 모두 감싸는 볼록 껍질의 꼭짓점을 구한다 (06장 6.3).

    기둥에 끊겨 마스크가 두 조각이어도 다각형 하나가 된다.
    """
    # findContours는 덩어리마다 바깥 윤곽의 점들을 준다
    contours, _ = cv2.findContours(
        mask.astype(np.uint8), cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE
    )
    # convexHull은 점들을 모두 감싸는 가장 작은 볼록 다각형을 준다
    hull = cv2.convexHull(np.vstack(contours)).reshape(-1, 2)
    return [[int(x), int(y)] for x, y in hull]


def sort_left_to_right(groups: list[Vehicle]) -> list[Vehicle]:
    """bbox 왼쪽 변(x1, 소수 버림)이 작은 순서로 늘어놓는다. det_id를 매기는 순서다 (9-4)."""
    return sorted(groups, key=lambda group: int(group["bbox"][0]))


def build_detections(groups: list[Vehicle]) -> list[dict]:
    """늘어놓은 묶음 목록을 04장 still_frames.detections 형식의 탐지 목록으로 바꾼다 (9-5).

    det_id는 받은 순서대로 1부터 매긴다. 키는 네 개뿐이고 차량 종류는 넣지 않는다.
    """
    return [
        {
            "det_id": number,
            "bbox": [int(v) for v in group["bbox"]],
            "conf": round(group["conf"], 2),
            "polygon": hull_polygon(group["mask"]),
        }
        for number, group in enumerate(groups, start=1)
    ]


def draw_check(
    image: np.ndarray, detections: list[dict], class_names: list[str], boxes: list[Det]
) -> np.ndarray:
    """확인용 이미지를 만든다: 가리기 전 화면 + 차량 다각형·번호·종류·conf + 얼굴·번호판 박스."""
    canvas = image.copy()
    polygons = [np.array(det["polygon"], dtype=np.int32) for det in detections]
    if polygons:
        # 다각형을 칠한 그림과 원래 그림을 섞어 옅게 칠한다
        filled = canvas.copy()
        cv2.fillPoly(filled, polygons, _VEHICLE_COLOR)
        canvas = cv2.addWeighted(filled, _FILL_ALPHA, canvas, 1 - _FILL_ALPHA, 0)
        cv2.polylines(canvas, polygons, True, _VEHICLE_COLOR, 2)
    for det, class_name in zip(detections, class_names, strict=True):
        x1, y1 = det["bbox"][:2]
        label = f"{det['det_id']} {class_name} {det['conf']:.2f}"
        # 글자 뒤에 검은 띠를 먼저 깔아 밝은 차 위에서도 읽히게 한다
        (text_w, text_h), _ = cv2.getTextSize(label, cv2.FONT_HERSHEY_SIMPLEX, 0.7, 2)
        cv2.rectangle(canvas, (x1, y1), (x1 + text_w + 8, y1 + text_h + 10), (0, 0, 0), -1)
        cv2.putText(
            canvas, label, (x1 + 4, y1 + text_h + 4), cv2.FONT_HERSHEY_SIMPLEX, 0.7, (255,) * 3, 2
        )
    for box in boxes:
        x1, y1, x2, y2 = box["bbox"]
        cv2.rectangle(canvas, (x1, y1), (x2, y2), _BOX_COLORS[box["cls"]], 2)
    return canvas


def detect_faces_plates(detector, image: np.ndarray) -> list[Det]:
    """프레임을 겹친 정사각형 타일로 나눠 얼굴·번호판을 탐지하고 박스를 합친다 (D-386 마).

    프레임을 통째로 넣으면 여백을 붙인 정사각형이 모델 입력 크기로 줄어든다 (D-414). 그래서 정사각형으로
    잘라 넣는다. 타일 한 변은 프레임 짧은 변과 모델 입력 크기 가운데 작은 값이라 줄어들지 않는다.
    """
    height, width = image.shape[:2]
    boxes: list[Det] = []
    for tile in tile_rects(width, height, min(width, height, MODEL_INPUT_SIZE)):
        boxes += detect_frame(detector, image, tile)  # 박스는 프레임 좌표로 온다
    # 겹친 띠에서는 같은 얼굴·번호판이 두 타일에 나온다. 감싸는 박스로 합쳐 가리는 범위가 줄지 않는다
    return merge_overlapping(boxes)


def blur_review_boxes(image: np.ndarray, boxes: list[list[int]]) -> None:
    """관리자가 검수에서 그린 박스를 얼굴·번호판과 같은 방식으로 흐린다 (D-462). image를 그 자리에서 바꾼다.

    박스를 사방으로 키워 프레임 안으로 자르고, 세기는 키우기 전 박스로 잰다.
    """
    height, width = image.shape[:2]
    whole = (0, 0, width, height)
    for bbox in boxes:
        box = to_display_box(expand_box(bbox), whole)
        if box is not None:
            blur_box(image, box, blur_sigma(bbox))


def mask_review_boxes(still_path: str, boxes: list[list[int]], out_path: str) -> None:
    """1단계가 가린 정지 장면에 검수 박스를 모두 흐려 새 파일로 쓴다 (D-461).

    늘 1단계 파일에서 시작해 박스를 모두 칠하므로, 두 번 돌려도 결과가 같다.
    """
    image = cv2.imread(still_path)
    if image is None:
        raise StillError(f"가린 정지 장면을 읽지 못했습니다: {still_path}")
    blur_review_boxes(image, boxes)
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    if not cv2.imwrite(out_path, image):
        raise StillError(f"가린 정지 장면을 쓰지 못했습니다: {out_path}")


def run_still(
    video_path: str, weights_path: str, model_dir: str, out_dir: str, yolo=None, detector=None
) -> None:
    """첫 프레임 1장으로 detections.json·0.jpg·0_check.jpg를 쓴다.

    yolo·detector를 주면 그 모델을 쓰고, 안 주면 스스로 연다 (D-445).
    """
    image = read_first_frame(video_path)
    height, width = image.shape[:2]
    whole = (0, 0, width, height)  # 프레임 전체. 흐릴 때 박스를 자르는 범위다

    # 차량은 가리기 전 프레임에서 탐지한다. 흐린 뒤에 탐지하면 차 경계가 흐려진다 (D-65)
    groups = sort_left_to_right(merge_duplicates(detect_vehicles(weights_path, image, yolo)))
    detections = build_detections(groups)

    if detector is None:
        check_model_dir(model_dir)
        detector, _ = load_detector(model_dir)
    boxes = detect_faces_plates(detector, image)

    masked = image.copy()  # 확인용 이미지는 가리기 전 화면이어야 해서 복사본을 흐린다
    faces, plates, _, _ = mask_frame(masked, boxes, whole)
    check = draw_check(image, detections, [group["cls"] for group in groups], boxes)

    os.makedirs(out_dir, exist_ok=True)
    list_path = os.path.join(out_dir, "detections.json")
    still_path = os.path.join(out_dir, "0.jpg")
    check_path = os.path.join(out_dir, "0_check.jpg")
    with open(list_path, "w") as list_file:
        json.dump(detections, list_file)
    cv2.imwrite(still_path, masked)
    cv2.imwrite(check_path, check)

    print(f"차량 {len(detections)}대 · 얼굴 박스 {faces} · 번호판 박스 {plates}")
    for path in (list_path, still_path, check_path):
        print(path)


if __name__ == "__main__":
    if len(sys.argv) != 5:
        print(
            "사용법: python -m pipeline.still <영상> <YOLO 가중치> <비식별화 모델 폴더> <출력 폴더>"
        )
        sys.exit(2)
    try:
        run_still(*sys.argv[1:5])
    except (StillError, DetectError) as e:
        print(f"오류: {e}")
        sys.exit(1)
