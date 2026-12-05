import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parking_lot_frontend/core/push.dart';

import '../finders.dart';
import '../fake_backend.dart';

Map<String, Object?> _video(String status) => {
  'video_id': 7,
  'case_id': 3,
  'original_filename': 'a.mp4',
  'status': status,
  'input_done': true,
  'raw_deleted': false,
  'masked_deleted': false,
  'created_at': '2026-11-20T10:00:00+09:00',
  'duration_sec': 86400.0,
  'view_expires_at': '2026-12-20T10:00:00+09:00',
  'queue_ahead': 0,
};

void main() {
  testWidgets('분석을 기다리는 화면에서 [알림 받기]를 누르면 허용을 묻고 40번으로 구독을 저장한다 (D-358, D-370)', (tester) async {
    Map<String, dynamic>? saved;
    final backend = FakeBackend({
      'GET /api/videos/7': (_) => json(_video('stage2_running')),
      'GET /api/push/public-key': (_) => json({'public_key': 'BKey'}),
      'PUT /api/push/subscription': (req) {
        saved = jsonDecode(req.body) as Map<String, dynamic>;
        return json(null, 204);
      },
    }, role: 'victim');
    final browser = FakeBrowser();
    await pumpApp(tester, backend, '/videos/7', browser: browser);

    expect(findText('분석이 끝나면 알려 드릴까요?'), findsOneWidget);
    expect(browser.subscribeCalls, 0); // 버튼을 누르기 전에는 묻지 않는다
    await tester.tap(findWidgetWithText(FilledButton, '알림 받기'));
    await settle(tester);
    expect(browser.permission, 'granted');
    expect(saved?['endpoint'], 'https://fcm.googleapis.com/fcm/send/test');
    expect(findText('분석이 끝나면 알려 드릴까요?'), findsNothing);
    expect(findText(pushStatusText(PushStatus.on)), findsOneWidget); // 스낵바
  });

  testWidgets('허용하지 않으면 구독을 보내지 않고 막혔다고 알린다', (tester) async {
    final backend = FakeBackend({
      'GET /api/videos/7': (_) => json(_video('queued')),
      'GET /api/push/public-key': (_) => json({'public_key': 'BKey'}),
    }, role: 'victim');
    final browser = FakeBrowser()..grantOnAsk = false;
    await pumpApp(tester, backend, '/videos/7', browser: browser);
    await tester.tap(findWidgetWithText(FilledButton, '알림 받기'));
    await settle(tester);
    expect(backend.calls, isNot(contains('PUT /api/push/subscription')));
    expect(findText(pushStatusText(PushStatus.blocked)), findsOneWidget);
  });

  testWidgets('서버에 키가 없거나 [닫기]로 닫으면 카드가 보이지 않는다', (tester) async {
    final noKey = FakeBackend({
      'GET /api/videos/7': (_) => json(_video('stage2_running')),
      'GET /api/push/public-key': (_) => json({'public_key': null}),
    }, role: 'victim');
    await pumpApp(tester, noKey, '/videos/7');
    expect(findText('분석이 끝나면 알려 드릴까요?'), findsNothing);
    await unmount(tester);

    final backend = FakeBackend({
      'GET /api/videos/7': (_) => json(_video('stage2_running')),
      'GET /api/push/public-key': (_) => json({'public_key': 'BKey'}),
    }, role: 'victim');
    final browser = FakeBrowser();
    await pumpApp(tester, backend, '/videos/7', browser: browser);
    await tester.tap(findWidgetWithText(TextButton, '닫기'));
    await tester.pump();
    expect(findText('분석이 끝나면 알려 드릴까요?'), findsNothing);
    expect(browser.local[pushPromptDismissedKey], '1');
  });

  testWidgets('설정의 분석 완료 알림 줄: 상태 글자와, 꺼져 있을 때만 [알림 받기] (D-370)', (tester) async {
    final backend = FakeBackend({
      'GET /api/push/public-key': (_) => json({'public_key': 'BKey'}),
      'PUT /api/push/subscription': (_) => json(null, 204),
    });
    await pumpApp(tester, backend, '/settings');
    expect(findText('분석 완료 알림'), findsOneWidget);
    expect(findText(pushStatusText(PushStatus.off)), findsOneWidget);
    await tester.ensureVisible(findWidgetWithText(OutlinedButton, '알림 받기'));
    await tester.tap(findWidgetWithText(OutlinedButton, '알림 받기'));
    await settle(tester);
    expect(findText(pushStatusText(PushStatus.on)), findsWidgets);
    expect(findWidgetWithText(OutlinedButton, '알림 받기'), findsNothing);
  });

  testWidgets('이미 허용한 브라우저로 로그인하면 묻지 않고 구독을 새 세션에 저장한다 (D-358 3번)', (tester) async {
    final backend = FakeBackend({
      'POST /api/auth/login': (_) => json(meJson('admin')),
      'GET /api/push/public-key': (_) => json({'public_key': 'BKey'}),
      'PUT /api/push/subscription': (_) => json(null, 204),
    });
    final browser = FakeBrowser()..permission = 'granted';
    await pumpApp(tester, backend, '/login', browser: browser);
    await tester.enterText(find.byType(TextField).at(0), 'admin1');
    await tester.enterText(find.byType(TextField).at(1), 'pw');
    await tester.tap(findWidgetWithText(FilledButton, '로그인'));
    await settle(tester);
    expect(backend.calls, contains('PUT /api/push/subscription'));
  });

  testWidgets('알림을 누르면 열린 탭이 그 영상 상태 화면으로 간다', (tester) async {
    final backend = FakeBackend({'GET /api/videos/7': (_) => json(_video('stage2_running'))});
    final browser = FakeBrowser();
    await pumpApp(tester, backend, '/videos', browser: browser);
    browser.opens.add('https://x.cloudfront.net/#/videos/7');
    await settle(tester);
    expect(backend.calls, contains('GET /api/videos/7'));
  });
}
