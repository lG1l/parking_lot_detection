"""빌린 입력의 좌표 옮기기와 골고루 짝짓기 (영상·라벨 파일 없이 돈다)."""

import numpy as np
from make_non_accident_inputs import assign_evenly, move_point


def test_move_point_scales_from_accident_car_to_non_accident_car():
    # 사고 차 [100,100,300,200] → 비사고 차 [100,100,500,300]: 가로·세로 2배
    assert move_point(200, 150, (100, 100, 300, 200), (100, 100, 500, 300)) == (300, 200)


def test_assign_evenly_keeps_borrow_counts_within_one():
    # 비사고 5개가 모두 0번 입력과 가장 많이 겹쳐도 0번은 3번까지만 빌려진다
    overlap = np.array([[0.9, 0.1]] * 5)
    picks = assign_evenly(overlap)
    assert sorted([picks.count(0), picks.count(1)]) == [2, 3]
