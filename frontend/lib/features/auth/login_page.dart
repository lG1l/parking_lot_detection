import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api.dart';
import '../../core/api/api_error.dart';
import '../../app/theme.dart';
import '../../core/push.dart';
import '../../core/session.dart';
import '../../core/widgets/common.dart';
import 'auth_stage.dart';

/// 2.1 로그인. 아래 [회원가입]으로 가입 화면에 간다 (D-356).
class LoginPage extends ConsumerStatefulWidget {
  const LoginPage({super.key});

  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage> {
  final _id = TextEditingController();
  final _password = TextEditingController();
  final _idFocus = FocusNode();
  final _passwordFocus = FocusNode();
  bool _busy = false;
  bool _showPassword = false;
  String? _idError;
  String? _passwordError;

  /// 서버가 로그인을 거절했을 때 버튼 위에 보이는 문구 (D-190).
  String? _loginError;

  @override
  void dispose() {
    _id.dispose();
    _password.dispose();
    _idFocus.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    if (_busy) return;
    // 두 칸을 함께 검사해 안내를 한 번에 보인다. 비었으면 서버를 부르지 않는다.
    final idError = _id.text.isEmpty ? '아이디를 입력하세요' : null;
    final passwordError = _password.text.isEmpty ? '비밀번호를 입력하세요' : null;
    if (idError != null || passwordError != null) {
      setState(() {
        _idError = idError;
        _passwordError = passwordError;
      });
      // 빈 칸으로 커서를 옮겨 바로 다시 입력할 수 있게 한다
      (idError != null ? _idFocus : _passwordFocus).requestFocus();
      return;
    }
    setState(() {
      _busy = true;
      _loginError = null;
    });
    // 백엔드 연결 필요: 1번 로그인
    await backendNotice(context, ref, '로그인');
    try {
      await ref.read(apiProvider).login(_id.text, _password.text);
      refreshSession(ref, account: true); // 역할(관리자·피해자)로 메뉴와 화면을 나눈다 (D-204)
      ref.read(pushProvider.notifier).sync(); // 새 세션에 푸시 구독을 다시 묶는다 (D-358)
      if (mounted) redirectTo(context, '/info');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _loginError = errorMessage(e.code));
      _passwordFocus.requestFocus();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final loginError = _loginError;
    // design_car: 카드 머리 + 아이콘 달린 유리 입력칸 둘 + 넓은 알약 버튼 + "또는" 줄 아래 회원가입
    final form = AutofillGroup(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AuthCardHeader(icon: Icons.lock_outline_rounded, title: '로그인', subtitle: '아이디와 비밀번호를 입력해 주세요.'),
          const SizedBox(height: 28),
          AuthField(
            label: '아이디',
            icon: Icons.person_outline_rounded,
            controller: _id,
            focusNode: _idFocus,
            error: _idError,
            onChanged: (_) {
              if (_idError != null) setState(() => _idError = null);
            },
            autofillHints: const [AutofillHints.username],
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 18),
          AuthField(
            label: '비밀번호',
            icon: Icons.key_rounded,
            controller: _password,
            focusNode: _passwordFocus,
            error: _passwordError,
            obscure: !_showPassword,
            suffix: IconButton(
              icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility, size: 20, color: noteColor),
              tooltip: _showPassword ? '비밀번호 숨기기' : '비밀번호 보기',
              onPressed: () => setState(() => _showPassword = !_showPassword),
            ),
            onChanged: (_) {
              if (_passwordError != null) setState(() => _passwordError = null);
            },
            autofillHints: const [AutofillHints.password],
            // Enter의 기본 동작(칸에서 포커스 빼기)을 막아, 안내가 뜬 뒤에도 바로 다시 입력할 수 있게 한다
            onEditingComplete: () {},
            onSubmitted: (_) => _login(),
          ),
          if (loginError != null) ...[
            const SizedBox(height: 16),
            // 서버 거절 안내: 빨간 띠를 두른 작은 상자
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                color: const Color(0x1AFF9A9A),
                border: const Border(left: BorderSide(color: failColor, width: 3)),
              ),
              child: Row(
                spacing: 8,
                children: [
                  const Icon(Icons.error_outline_rounded, size: 18, color: failColor),
                  Expanded(
                    child: WordText(loginError, style: const TextStyle(fontSize: 13, color: failColor)),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 28),
          SizedBox(
            height: 52,
            child: FilledButton(
              onPressed: _busy ? null : _login,
              style: FilledButton.styleFrom(shape: const StadiumBorder()),
              child: _busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const WordText('로그인', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            ),
          ),
          const SizedBox(height: 22),
          const Row(
            spacing: 12,
            children: [
              Expanded(child: Divider(color: lineColor)),
              WordText('또는', style: TextStyle(fontSize: 12, color: noteColor)),
              Expanded(child: Divider(color: lineColor)),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const WordText('계정이 없으신가요?', style: TextStyle(fontSize: 14, color: subColor)),
              TextButton(
                onPressed: () => context.go('/signup'),
                child: const WordText('회원가입', style: TextStyle(fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        ],
      ),
    );
    // 왼쪽: 로고 + 큰 제목
    // design_car: 사진 무대 위 흰 제목 + 유리 카드 양식
    return AuthStage(
      heading: const AuthHeading(title: '로그인하고 사건을 확인하세요', strong: '사건'),
      form: form,
      formWidth: 440,
    );
  }
}
