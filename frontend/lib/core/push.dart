import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api/api.dart';
import 'browser/browser.dart';

/// 분석 완료 웹 푸시 상태 (D-358, D-370).
enum PushStatus {
  /// 이 브라우저가 푸시를 못 쓰거나(HTTP·미지원) 서버에 VAPID 키가 없다.
  unavailable,

  /// 아직 알림을 허용하지 않았다(묻지 않았거나 허용 창을 닫았다).
  off,

  /// 허용했고 이 세션으로 구독을 저장했다.
  on,

  /// 브라우저 설정에서 알림을 막았다. 앱이 다시 물을 수 없다.
  blocked,
}

/// 39번 VAPID 공개 키. 서버에 설정이 없거나 못 읽으면 null이다.
final pushKeyProvider = FutureProvider<String?>((ref) async {
  try {
    return await ref.read(apiProvider).pushPublicKey();
  } catch (_) {
    return null;
  }
});

final pushProvider = NotifierProvider<PushNotifier, PushStatus>(PushNotifier.new);

/// 안내 카드를 [닫기]로 닫았는지 (브라우저 localStorage).
const pushPromptDismissedKey = 'push_prompt_dismissed';

class PushNotifier extends Notifier<PushStatus> {
  @override
  PushStatus build() => _fromPermission(ref.read(browserProvider).pushPermission());

  static PushStatus _fromPermission(String p) => switch (p) {
    'granted' => PushStatus.on,
    'denied' => PushStatus.blocked,
    'default' => PushStatus.off,
    _ => PushStatus.unavailable,
  };

  /// [알림 받기]를 눌렀을 때. 허용을 묻고, 허용하면 구독을 40번으로 저장한다. 바뀐 상태를 돌려준다.
  Future<PushStatus> enable() async {
    final key = await ref.read(pushKeyProvider.future);
    if (key == null) return state = PushStatus.unavailable;
    final browser = ref.read(browserProvider);
    final sub = await browser.subscribePush(key, ask: true);
    if (sub == null) {
      // 허용 창을 닫았으면 그대로 off, 막았으면 blocked. 허용했는데 구독이 실패했으면 off로 둔다
      final p = _fromPermission(browser.pushPermission());
      return state = p == PushStatus.on ? PushStatus.off : p;
    }
    try {
      await ref.read(apiProvider).savePushSubscription(sub); // 40
      return state = PushStatus.on;
    } catch (_) {
      return state = PushStatus.off;
    }
  }

  /// 로그인한 뒤(새 세션) 이미 허용한 브라우저면 묻지 않고 다시 구독을 저장한다.
  /// 구독은 세션에 묶여 로그아웃하면 서버에서 지워지기 때문이다 (D-358 3번).
  Future<void> sync() async {
    final browser = ref.read(browserProvider);
    if (browser.pushPermission() != 'granted') return;
    final key = await ref.read(pushKeyProvider.future);
    if (key == null) return;
    final sub = await browser.subscribePush(key, ask: false);
    if (sub == null) return;
    try {
      await ref.read(apiProvider).savePushSubscription(sub); // 40
      state = PushStatus.on;
    } catch (_) {}
  }
}

/// 상태별 설명 (설정 화면, 안내 뒤 스낵바).
String pushStatusText(PushStatus s) => switch (s) {
  PushStatus.on => '분석이 끝나면 크롬 알림으로 알려 드립니다.',
  PushStatus.off => '알림을 받지 않고 있습니다.',
  PushStatus.blocked => '브라우저에서 알림이 막혀 있습니다. 주소창 왼쪽 자물쇠 아이콘에서 알림을 허용해 주세요.',
  PushStatus.unavailable => '이 브라우저에서는 알림을 받을 수 없습니다.',
};
