import pytest

from pipeline.candidates.s1_base.video import SAMPLING_FPS
from pipeline.candidates.s3_tracks.channel_a import TrackBox
from pipeline.candidates.s3_tracks.parking_spots import (
    IN_SPOT_RATIO,
    PARKED_WATCH_SEC,
    SAME_SPOT_IOU,
    ParkingSpots,
    in_spot_ratio,
    iou,
)

# 주차된 차의 사각형. 폭 100, 높이 50
PARKED = (100.0, 100.0, 200.0, 150.0)
# 옆 자리에 주차된 차
NEIGHBOR = (210.0, 100.0, 310.0, 150.0)
# 지켜보는 시간을 넘기는 데 필요한 프레임 수
WATCH_FRAMES = round(PARKED_WATCH_SEC * SAMPLING_FPS) + 1


def _car(track_id, bbox, cls="car"):
    return TrackBox(track_id, cls, bbox)


def _shift(bbox, dx):
    return (bbox[0] + dx, bbox[1], bbox[2] + dx, bbox[3])


def _run(boxes):
    """1번 차 트랙이 프레임마다 boxes의 사각형으로 보였을 때의 주차 자리."""
    parking = ParkingSpots()
    for index, bbox in enumerate(boxes):
        parking.update(index / SAMPLING_FPS, [_car(1, bbox)])
    return parking.spots


def _parked_spots(*bboxes):
    """bboxes의 차들이 지켜보는 시간 동안 멈춰 있어 자리가 생긴 상태."""
    parking = ParkingSpots()
    for index in range(WATCH_FRAMES):
        tracks = [_car(number + 1, bbox) for number, bbox in enumerate(bboxes)]
        parking.update(index / SAMPLING_FPS, tracks)
    return parking


def test_iou는_겹친_넓이를_합친_넓이로_나눈다():
    assert iou(PARKED, PARKED) == 1.0
    assert iou(PARKED, NEIGHBOR) == 0.0
    # 폭의 절반이 겹친다: 겹친 넓이 50×50, 합친 넓이 150×50
    assert iou(PARKED, _shift(PARKED, 50)) == pytest.approx(1 / 3)


def test_자리_안_비율은_자리_전체를_합친_영역으로_잰다():
    # 두 자리에 반씩 걸친 사각형. 사이의 빈 틈 10칸만 자리 밖이다
    across = (150.0, 100.0, 260.0, 150.0)
    assert in_spot_ratio(across, [PARKED]) == pytest.approx(50 / 110)
    assert in_spot_ratio(across, [PARKED, NEIGHBOR]) == pytest.approx(100 / 110)
    # 같은 자리를 여러 번 기억해도 두 번 세지 않는다
    assert in_spot_ratio(PARKED, [PARKED, PARKED]) == 1.0


# Task.md 9절 1번
def test_처음부터_지켜보는_시간_동안_그대로인_차만_자리를_만든다():
    # 처음부터 같은 사각형이 지켜보는 시간보다 길게 이어진다. YOLO 사각형이 몇 픽셀 흔들려도 그대로다
    jitter = [_shift(PARKED, index % 2 * 3) for index in range(WATCH_FRAMES)]
    assert iou(PARKED, _shift(PARKED, 3)) >= SAME_SPOT_IOU
    assert _run(jitter) == [PARKED]
    # 지켜보는 시간보다 짧은 트랙
    assert _run([PARKED] * (WATCH_FRAMES - 1)) == []
    # 움직이며 들어와 중간에만 오래 멈춘 트랙. 멈춘 곳은 자리가 아니다
    moving_in = [_shift(PARKED, -200 + 40 * index) for index in range(5)]
    assert _run(moving_in + [PARKED] * (WATCH_FRAMES * 2)) == []


def test_차가_아닌_트랙은_자리를_만들지_않는다():
    parking = ParkingSpots()
    for index in range(WATCH_FRAMES):
        parking.update(index / SAMPLING_FPS, [_car(1, PARKED, cls="person")])
    assert parking.spots == []


# Task.md 9절 2번
def test_자리_안의_차가_자리_밖에_걸친_차와_겹치면_가려진_주차_차다():
    parking = _parked_spots(PARKED)
    # 가려져 사각형이 줄었다. 줄어든 사각형도 자리 안이다
    shrunk = _car(1, (100.0, 100.0, 170.0, 150.0))
    # 지나가는 차. 자리와 조금 겹치지만 대부분 밖이다
    passing = _car(9, (160.0, 120.0, 400.0, 260.0))
    assert parking.is_occluded_parked(shrunk, [shrunk, passing])
    # 사람이 가려도 같다
    person = _car(9, (160.0, 80.0, 190.0, 200.0), cls="person")
    assert not parking.is_inside(person.bbox)
    assert parking.is_occluded_parked(shrunk, [shrunk, person])
    # 가리는 지나가는 차 쪽은 자리 밖이라 가려진 주차 차가 아니다 (지금 판정으로 넘어간다)
    assert not parking.is_occluded_parked(passing, [shrunk, passing])


def test_옆_자리로_뛰거나_두_자리를_합쳐_잡은_사각형도_자리_안이다():
    parking = _parked_spots(PARKED, NEIGHBOR)
    passing = _car(9, (120.0, 130.0, 500.0, 300.0))
    # 트랙이 옆 차로 뛰었다
    jumped = _car(1, NEIGHBOR)
    assert parking.is_occluded_parked(jumped, [jumped, passing])
    # 주차 차 두 대를 한 사각형으로 잡았다
    merged = _car(1, (100.0, 100.0, 310.0, 150.0))
    assert in_spot_ratio(merged.bbox, parking.spots) >= IN_SPOT_RATIO
    assert parking.is_occluded_parked(merged, [merged, passing])


# Task.md 9절 3번
def test_겹치는_것이_없거나_자리_안의_다른_차뿐이면_지금_판정으로_넘어간다():
    parking = _parked_spots(PARKED, NEIGHBOR)
    parked = _car(1, PARKED)
    # 겹치는 사각형이 없다
    far = _car(9, (400.0, 100.0, 500.0, 150.0))
    assert not parking.is_occluded_parked(parked, [parked, far])
    # 겹치는 것이 자리 안의 다른 차(옆 주차 차의 사각형이 흔들려 넘어옴)뿐이다
    neighbor = _car(2, _shift(NEIGHBOR, -15))
    assert parking.is_inside(neighbor.bbox)
    assert not parking.is_occluded_parked(parked, [parked, neighbor])
    # 겹치는 것이 클래스가 차·사람이 아닌 트랙이다
    cone = _car(9, (160.0, 120.0, 400.0, 260.0), cls="traffic cone")
    assert not parking.is_occluded_parked(parked, [parked, cone])


# Task.md 9절 4번
def test_자리_밖으로_걸친_나가는_차는_다른_차와_겹쳐도_지금_판정으로_넘어간다():
    parking = _parked_spots(PARKED)
    # 주차 차가 빠져나가는 중이다. 사각형의 절반만 자리 안이다
    leaving = _car(1, _shift(PARKED, 50))
    assert not parking.is_inside(leaving.bbox)
    passing = _car(9, (160.0, 120.0, 400.0, 260.0))
    assert not parking.is_occluded_parked(leaving, [leaving, passing])
