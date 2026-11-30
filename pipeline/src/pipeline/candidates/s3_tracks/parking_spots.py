"""주차 자리를 기억하고, 그 자리의 차가 지나가는 차·사람에 가려졌는지 판정한다 (06장 6.5 "탐지 채널").

지나가는 차가 주차된 차를 가리면 YOLO 사각형이 줄거나 옆 차로 뛰어, 멈춘 차가 움직인 것처럼 보인다.
"주차 자리 안의 차 사각형이 자리 밖에 걸친 차·사람 사각형과 겹치는 동안"은 멈춘 차로 본다.
좌표는 모두 줄인 프레임 기준이다.
"""

from dataclasses import dataclass, field

import numpy as np

from pipeline.candidates.s3_tracks.blob_tracks import VEHICLE_CLASSES
from pipeline.candidates.s3_tracks.channel_a import TrackBox

# 01장 1.6 "주차 자리 시작값". 팀장이 정한 값이라 임의로 바꾸지 않는다
# 차 트랙이 처음 나타난 때부터 이 시간 동안 사각형이 그대로면 주차된 차로 본다
PARKED_WATCH_SEC = 3.0
# "그대로"의 기준. 그 시간 동안 모든 사각형이 첫 사각형과 IoU가 이 값 이상이어야 한다
SAME_SPOT_IOU = 0.8
# 사각형 넓이 중 주차 자리(전체를 합친 영역) 안에 든 비율이 이 값 이상이면 "자리 안", 미만이면 "자리 밖"
IN_SPOT_RATIO = 0.7

# 주차된 차를 가릴 수 있는 것: 차와 사람. 클래스 없는 덩어리는 가리는 쪽으로 보지 않는다 (한계)
OCCLUDER_CLASSES = (*VEHICLE_CLASSES, "person")

# 시각을 소수로 다루다 생기는 오차를 흡수하는 값 (초)
_TIME_EPS = 1e-6

BBox = tuple[float, float, float, float]


def iou(a: BBox, b: BBox) -> float:
    """두 사각형이 겹친 넓이 ÷ 합친 넓이 (0~1). 똑같으면 1, 안 겹치면 0이다."""
    overlap = _overlap_area(a, b)
    union = _area(a) + _area(b) - overlap
    return overlap / union if union > 0 else 0.0


def boxes_overlap(a: BBox, b: BBox) -> bool:
    """두 사각형이 조금이라도 겹치는가. 변만 맞닿은 것은 겹친 것이 아니다."""
    return _overlap_area(a, b) > 0


def _area(box: BBox) -> float:
    return max(0.0, box[2] - box[0]) * max(0.0, box[3] - box[1])


def _overlap_area(a: BBox, b: BBox) -> float:
    width = min(a[2], b[2]) - max(a[0], b[0])
    height = min(a[3], b[3]) - max(a[1], b[1])
    return width * height if width > 0 and height > 0 else 0.0


def in_spot_ratio(bbox: BBox, spots: list[BBox]) -> float:
    """사각형 넓이 중 주차 자리들 안에 든 비율 (0~1).

    자리 하나씩이 아니라 기억된 자리 전체를 합친 영역으로 잰다. 사각형이 뛰어 주차 차 두 대를
    한 사각형으로 잡아도 "자리 안"으로 보기 위해서다. 자리끼리 겹친 곳을 두 번 세지 않도록
    사각형 크기의 빈 그림에 자리를 칠한 뒤 칠해진 칸을 센다. 좌표는 가장 가까운 픽셀로 맞춘다.
    """
    x1, y1, x2, y2 = (round(v) for v in bbox)
    if x1 >= x2 or y1 >= y2:
        return 0.0
    covered = np.zeros((y2 - y1, x2 - x1), bool)
    for spot in spots:
        sx1, sy1, sx2, sy2 = (round(v) for v in spot)
        # 그림의 왼쪽 위가 (0, 0)이 되게 옮기고, 그림 밖으로 나간 부분은 잘라 낸다
        left, top = max(sx1 - x1, 0), max(sy1 - y1, 0)
        right, bottom = min(sx2 - x1, x2 - x1), min(sy2 - y1, y2 - y1)
        if left < right and top < bottom:
            covered[top:bottom, left:right] = True
    return float(covered.mean())


@dataclass
class _Watch:
    """아직 주차된 차인지 지켜보는 중인 차 트랙. 첫 사각형과 처음 나타난 시각을 든다."""

    first_bbox: BBox
    first_sec: float


@dataclass
class ParkingSpots:
    """영상 하나에 하나 만든다. 프레임마다 update를 부른 뒤 is_occluded_parked로 묻는다.

    자리는 트랙 번호가 아니라 위치(사각형)로 기억한다. 가려지면 트랙 번호가 끊기거나 옮겨 붙기 때문이다.
    """

    spots: list[BBox] = field(default_factory=list)
    # 트랙 번호 → 지켜보는 중인 정보. 판정이 끝난 트랙은 None이다 (다시 지켜보지 않는다).
    # 트랙 중간에 잠깐 멈춘 곳은 자리가 아니므로, 처음 나타난 때의 한 번만 본다
    _watching: dict[int, _Watch | None] = field(default_factory=dict)

    def update(self, time_sec: float, tracks: list[TrackBox]) -> None:
        """이 프레임의 차 트랙을 보고, 처음부터 PARKED_WATCH_SEC 동안 그대로였던 트랙의 첫 사각형을 자리로 기억한다."""
        for track in tracks:
            if track.cls not in VEHICLE_CLASSES:
                continue
            if track.track_id not in self._watching:
                self._watching[track.track_id] = _Watch(track.bbox, time_sec)
                continue
            watch = self._watching[track.track_id]
            if watch is None:
                continue
            if iou(track.bbox, watch.first_bbox) < SAME_SPOT_IOU:
                # 지켜보는 동안 움직였다. 주차된 차가 아니다
                self._watching[track.track_id] = None
            elif time_sec - watch.first_sec >= PARKED_WATCH_SEC - _TIME_EPS:
                self.spots.append(watch.first_bbox)
                self._watching[track.track_id] = None

    def is_inside(self, bbox: BBox) -> bool:
        """사각형이 주차 자리 안인가."""
        return in_spot_ratio(bbox, self.spots) >= IN_SPOT_RATIO

    def is_occluded_parked(self, track: TrackBox, tracks: list[TrackBox]) -> bool:
        """가려진 주차 차인가. tracks는 같은 프레임의 채널 A 트랙 전체다.

        자리 안의 차 사각형이, 자리 밖에 걸친 차·사람 사각형과 겹칠 때만 참이다.
        가리는 쪽을 "자리 밖"으로 가르지 않으면, 주차된 차 옆으로 들어오는 새 차의 진짜 움직임까지 무시된다.
        거짓이면 부르는 쪽이 원래의 멈춘 차 판정을 그대로 쓴다.
        """
        if track.cls not in VEHICLE_CLASSES or not self.is_inside(track.bbox):
            return False
        return any(
            other.track_id != track.track_id
            and other.cls in OCCLUDER_CLASSES
            and boxes_overlap(track.bbox, other.bbox)
            and not self.is_inside(other.bbox)
            for other in tracks
        )
