import 'package:flutter_test/flutter_test.dart';
import 'package:parking_lot_frontend/app/theme.dart';
import 'package:parking_lot_frontend/core/widgets/common.dart';

void main() {
  test('상태 글자마다 07장 2.2의 점 색을 고르고, 모르는 글자는 예외 없이 회색이다 (D-305)', () {
    // design_car: 기다리는 상태는 진한 회청, 내가 할 일은 진한 분홍
    expect(statusDotStyle('업로드 중').dot, waitingStatusColor);
    expect(statusDotStyle('대기 중').dot, waitingStatusColor);
    expect(statusDotStyle('분석 중').dot, waitingStatusColor);
    expect(statusDotStyle('입력 대기 중').dot, waitingStatusColor); // 관리자가 피해자 입력을 기다림
    expect(statusDotStyle('업로드 필요').dot, actionStatusColor); // 관리자 할 일
    expect(statusDotStyle('검수 필요').dot, actionStatusColor); // 관리자 할 일 (D-463)
    expect(statusDotStyle('검수 중').dot, waitingStatusColor);
    expect(statusDotStyle('사전 입력 필요').dot, actionStatusColor); // 피해자 할 일
    expect(statusDotStyle('확인 완료').dot, pointColor);
    expect(statusDotStyle('후보 선택 가능').dot, actionStatusColor);
    expect(statusDotStyle('분석 실패').dot, failChipColor);
    expect(statusDotStyle('업로드 확인 안 됨').dot, failChipColor);
    expect(statusDotStyle('수락 대기 중').dot, isNull); // 속이 빈 테두리
    expect(statusDotStyle('종료됨').dot, isNull);
    expect(statusDotStyle('분석 완료').dot, inkColor);
    expect(statusDotStyle('처음 보는 상태').dot, waitingStatusColor);
  });

  test('design_car: 점과 글자는 같은 색이다 (빈 점은 글자색 테두리)', () {
    for (final label in [
      '업로드 중',
      '대기 중',
      '분석 중',
      '입력 대기 중',
      '업로드 필요',
      '사전 입력 필요',
      '확인 완료',
      '후보 선택 가능',
      '분석 실패',
      '분석 완료',
    ]) {
      final style = statusDotStyle(label);
      expect(style.dot, style.text, reason: label);
    }
  });
}
