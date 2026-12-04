import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parking_lot_frontend/features/auth/auth_stage.dart';
import 'package:parking_lot_frontend/features/auth/signup_rules.dart';

import '../finders.dart';
import '../fake_backend.dart';

void main() {
  group('가입 입력 규칙은 서버와 같다 (D-356)', () {
    test('아이디: 영소문자·숫자 4~20자', () {
      expect(loginIdError(''), isNotNull);
      expect(loginIdError('abc'), isNotNull);
      expect(loginIdError('Abcd'), isNotNull); // 대문자 안 됨
      expect(loginIdError('ab_cd'), isNotNull);
      expect(loginIdError('parkadmin1'), isNull);
      expect(loginIdError('a' * 21), isNotNull);
    });

    test('비밀번호: 2종류면 10자, 3종류면 8자, 아이디와 다르게, ASCII 64자까지', () {
      expect(passwordError('abcdefgh12', 'id'), isNull); // 2종류 10자
      expect(passwordError('abcdefg12', 'id'), passwordRule); // 2종류 9자
      expect(passwordError('Abcdef1!', 'id'), isNull); // 4종류 8자
      expect(passwordError('Abcdef1', 'id'), passwordRule); // 7자
      expect(passwordError('abcdefghijkl', 'id'), passwordRule); // 1종류
      expect(passwordError('parkadmin12', 'parkadmin12'), isNotNull); // 아이디와 같음
      expect(passwordError('비밀번호Abc123!', 'id'), isNotNull); // ASCII 아님
      expect(passwordError('Aa1!${'a' * 61}', 'id'), isNotNull); // 65자
    });

    test('이름: 1~20자, 공백만은 안 됨', () {
      expect(nameError('  '), isNotNull);
      expect(nameError('김관리'), isNull);
      expect(nameError('가' * 21), isNotNull);
    });
  });

  testWidgets('로그인 화면의 [회원가입]으로 가입 화면에 간다 (2.1, D-356)', (tester) async {
    await pumpApp(tester, FakeBackend({}), '/login');
    await tester.tap(findWidgetWithText(TextButton, '회원가입'));
    await settle(tester);
    expect(findText('카카오 인증하고 가입하기'), findsOneWidget);
    await tester.tap(findWidgetWithText(TextButton, '로그인'));
    await settle(tester);
    expect(findWidgetWithText(FilledButton, '로그인'), findsOneWidget);
  });

  testWidgets('빈 칸이면 보내지 않고, 다 맞으면 35번 뒤 카카오 인증 주소로 옮긴다 (D-356)', (tester) async {
    Map<String, dynamic>? sent;
    final backend = FakeBackend({
      'POST /api/auth/signup/start': (req) {
        sent = jsonDecode(req.body) as Map<String, dynamic>;
        return json({'authorize_url': 'https://kauth.kakao.com/oauth/authorize?state=x'});
      },
    });
    final browser = FakeBrowser();
    await pumpApp(tester, backend, '/signup', browser: browser);

    await tester.tap(findText('카카오 인증하고 가입하기'));
    await tester.pump();
    expect(findText('역할을 고르세요'), findsOneWidget);
    expect(findText('아이디를 입력하세요'), findsOneWidget);
    expect(backend.calls, isNot(contains('POST /api/auth/signup/start')));

    await tester.tap(findText('주차장 관리자'));
    Future<void> enter(String label, String text) => tester.enterText(
      find.descendant(of: findWidgetWithText(AuthField, label), matching: find.byType(TextField)),
      text,
    );
    await enter('아이디', 'parkadmin1');
    await enter('이름', ' 김관리 ');
    await enter('비밀번호', 'Parking2026!');
    await enter('비밀번호 확인', 'Parking2026');
    await tester.tap(findText('카카오 인증하고 가입하기'));
    await tester.pump();
    expect(findText('비밀번호가 서로 다릅니다'), findsOneWidget);

    await enter('비밀번호 확인', 'Parking2026!');
    await tester.tap(findText('카카오 인증하고 가입하기'));
    await settle(tester);
    expect(sent, {'login_id': 'parkadmin1', 'password': 'Parking2026!', 'name': '김관리', 'role': 'admin'});
    expect(browser.visited, ['https://kauth.kakao.com/oauth/authorize?state=x']);
  });

  testWidgets('이미 있는 아이디면 아이디 칸 아래에 알린다 (35번 LOGIN_ID_TAKEN)', (tester) async {
    final backend = FakeBackend({'POST /api/auth/signup/start': (_) => apiError(409, 'LOGIN_ID_TAKEN')});
    await pumpApp(tester, backend, '/signup');
    await tester.tap(findText('피해자'));
    Future<void> enter(String label, String text) => tester.enterText(
      find.descendant(of: findWidgetWithText(AuthField, label), matching: find.byType(TextField)),
      text,
    );
    await enter('아이디', 'victim01');
    await enter('이름', '홍길동');
    await enter('비밀번호', 'Victim2026!');
    await enter('비밀번호 확인', 'Victim2026!');
    await tester.tap(findText('카카오 인증하고 가입하기'));
    await settle(tester);
    expect(findText(signupErrorMessage('LOGIN_ID_TAKEN')), findsOneWidget);
  });

  testWidgets('카카오 콜백이 돌려보낸 오류를 맨 위에 보인다 (36번 error=)', (tester) async {
    await pumpApp(tester, FakeBackend({}), '/signup?error=KAKAO_ALREADY_USED');
    expect(findText(signupErrorMessage('KAKAO_ALREADY_USED')), findsOneWidget);
  });

  test('가입 표시는 같은 아이디이고 15분 안일 때만 믿는다 (D-371)', () {
    final now = DateTime(2026, 11, 29, 12);
    expect(
      isFreshSignup(signupPendingValue('parkadmin1', now), 'parkadmin1', now.add(const Duration(minutes: 3))),
      isTrue,
    );
    expect(isFreshSignup(signupPendingValue('parkadmin1', now), 'other', now), isFalse);
    expect(
      isFreshSignup(signupPendingValue('parkadmin1', now), 'parkadmin1', now.add(const Duration(minutes: 16))),
      isFalse,
    );
    expect(isFreshSignup('', 'parkadmin1', now), isFalse);
    expect(isFreshSignup(null, 'parkadmin1', now), isFalse);
  });

  testWidgets('카카오 가입을 마치고 돌아오면 이용 안내에서 환영 창을 한 번 띄운다 (D-371)', (tester) async {
    final browser = FakeBrowser(local: {signupPendingKey: signupPendingValue('parking_admin', DateTime.now())});
    await pumpApp(tester, FakeBackend({}), '/', browser: browser);
    expect(findText(welcomeTitle), findsOneWidget);
    expect(findTextContaining('환영합니다, parking_admin님!'), findsOneWidget);
    expect(browser.local[signupPendingKey], ''); // 표시는 한 번 쓰고 지운다
    await tester.tap(findWidgetWithText(FilledButton, '시작하기'));
    await settle(tester);
    expect(findText(welcomeTitle), findsNothing);
  });

  testWidgets('다른 계정으로 로그인돼 있거나 표시가 없으면 환영 창이 없다', (tester) async {
    final browser = FakeBrowser(local: {signupPendingKey: signupPendingValue('someone', DateTime.now())});
    await pumpApp(tester, FakeBackend({}), '/', browser: browser);
    expect(findText(welcomeTitle), findsNothing);
  });

  testWidgets('비밀번호와 비밀번호 확인은 눈 아이콘으로 따로 보기·숨기기 한다', (tester) async {
    await pumpApp(tester, FakeBackend({}), '/signup');
    TextField field(String label) => tester.widget<TextField>(
      find.descendant(of: findWidgetWithText(AuthField, label), matching: find.byType(TextField)),
    );
    expect(field('비밀번호').obscureText, isTrue);
    expect(field('비밀번호 확인').obscureText, isTrue);
    await tester.tap(find.byTooltip('비밀번호 확인 보기'));
    await tester.pump();
    expect(field('비밀번호').obscureText, isTrue);
    expect(field('비밀번호 확인').obscureText, isFalse);
    await tester.tap(find.byTooltip('비밀번호 보기'));
    await tester.pump();
    expect(field('비밀번호').obscureText, isFalse);
  });
}
