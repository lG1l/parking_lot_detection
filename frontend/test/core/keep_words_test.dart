import 'package:flutter_test/flutter_test.dart';
import 'package:parking_lot_frontend/core/widgets/common.dart';

void main() {
  test('맥이 자모로 풀어 쓴 한글 파일 이름을 완성형으로 합친다', () {
    // "테스트 영상.mp4"를 NFD(첫소리·가운뎃소리·끝소리 자모)로 쓴 것
    const nfd = '테스트 영상.mp4';
    expect(composeHangul(nfd), '테스트 영상.mp4');
    expect(plainWords(keepWords(nfd)), '테스트 영상.mp4');
    expect(composeHangul('CH01.mp4'), 'CH01.mp4');
  });

  test('줄바꿈 금지 문자는 보이는 글자 사이에만 넣어 이모지를 쪼개지 않는다', () {
    expect(keepWords('다시 시도'), '다⁠시 시⁠도');
    expect(keepWords('a😀b'), 'a⁠😀⁠b');
  });
}
