import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/api/api.dart';
import '../../core/api/api_error.dart';
import '../../core/browser/browser.dart';
import '../../core/widgets/common.dart';
import 'signup_rules.dart';

/// 카카오 버튼 색 (카카오 디자인 가이드: 노랑 바탕 + 85% 검정 글자).
const _kakaoYellow = Color(0xFFFEE500);
const _kakaoText = Color(0xD9000000);

/// 2.1-1 회원가입 (D-356, D-369). 아이디·이름·비밀번호·역할을 넣고 35번으로 시작한 뒤, 같은 탭에서 카카오 인증으로 간다.
/// 인증이 끝나면 36번 콜백이 `/`로 보내 로그인된 채로 이용 안내가 열린다.
/// 실패하면 콜백이 `/#/signup?error=<code>`로 돌려보내고, 이 화면이 [error]를 맨 위에 보인다.
class SignupPage extends ConsumerStatefulWidget {
  const SignupPage({super.key, this.error});

  final String? error;

  @override
  ConsumerState<SignupPage> createState() => _SignupPageState();
}

class _SignupPageState extends ConsumerState<SignupPage> {
  final _id = TextEditingController();
  final _name = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  String? _role; // 'admin' | 'victim'
  bool _busy = false;
  bool _showPassword = false;
  bool _showConfirm = false; // 비밀번호 확인 칸은 따로 보기·숨기기

  /// [가입]을 한 번 누른 뒤부터 칸마다 안내를 보인다. 처음부터 빨간 글자를 보이지 않는다.
  bool _tried = false;

  /// 서버가 거절했을 때 버튼 위에 보이는 안내. 콜백이 돌려보낸 오류도 여기에 둔다.
  String? _serverError;

  /// 35번이 아이디가 이미 있다고 했을 때. 아이디 칸 아래에 보인다.
  String? _idTaken;

  @override
  void initState() {
    super.initState();
    final e = widget.error;
    if (e != null && e.isNotEmpty) {
      _serverError = signupErrorMessage(e);
      ref.read(browserProvider).writeLocal(signupPendingKey, ''); // 실패해 돌아왔으면 가입 표시를 지운다
    }
  }

  @override
  void dispose() {
    for (final c in [_id, _name, _password, _confirm]) {
      c.dispose();
    }
    super.dispose();
  }

  String? get _idError => _idTaken ?? loginIdError(_id.text);
  String? get _nameError => nameError(_name.text);
  String? get _passwordError => passwordError(_password.text, _id.text);
  String? get _confirmError => confirmError(_confirm.text, _password.text);
  String? get _roleError => _role == null ? '역할을 고르세요' : null;

  bool get _valid =>
      _idError == null && _nameError == null && _passwordError == null && _confirmError == null && _roleError == null;

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _tried = true;
      _serverError = null;
    });
    if (!_valid) return;
    setState(() => _busy = true);
    try {
      final url = await ref
          .read(apiProvider)
          .signupStart(loginId: _id.text, password: _password.text, name: _name.text.trim(), role: _role!); // 35
      if (!mounted) return;
      // 돌아왔을 때 환영 창을 띄우려고 가입 중이라는 표시를 남긴다 (D-371)
      ref.read(browserProvider).writeLocal(signupPendingKey, signupPendingValue(_id.text, DateTime.now()));
      // 카카오 인증 화면으로 같은 탭에서 옮긴다. 앱 안 주소(데모)면 라우터로 간다
      if (url.startsWith('http')) {
        ref.read(browserProvider).goTo(url);
      } else {
        context.go(url);
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        if (e.code == 'LOGIN_ID_TAKEN') {
          _idTaken = signupErrorMessage(e.code);
        } else {
          _serverError = signupErrorMessage(e.code);
        }
        _busy = false;
      });
    }
  }

  Widget _field({
    required String label,
    required TextEditingController controller,
    String? error,
    String? help,
    bool obscure = false,
    Widget? suffix,
    List<String>? autofill,
    ValueChanged<String>? onChanged,
    int? maxLength,
  }) => UnderlineField(
    label: label,
    child: TextField(
      controller: controller,
      obscureText: obscure,
      maxLength: maxLength,
      autofillHints: autofill,
      textInputAction: TextInputAction.next,
      onChanged: (v) {
        onChanged?.call(v);
        setState(() {});
      },
      decoration: InputDecoration(
        errorText: _tried ? error : null,
        helperText: help,
        helperMaxLines: 2,
        counterText: '',
        suffixIcon: suffix,
      ),
    ),
  );

  Widget _roleChoice(String role, String title, String detail) {
    final selected = _role == role;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => setState(() => _role = role),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: selected ? focusLineColor : lineColor, width: selected ? 2 : 1),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                      size: 18,
                      color: selected ? focusLineColor : subColor,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      title,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: inkColor),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(detail, style: const TextStyle(fontSize: 13, color: subColor, height: 1.4)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final narrow = isNarrow(context);
    final serverError = _serverError;
    final roleError = _tried ? _roleError : null;
    // 오른쪽: 로그인 화면과 같은 검은 윗선 + 밑줄 입력칸 + 넓은 알약 버튼 (D-305)
    final form = Container(
      padding: const EdgeInsets.only(top: 8),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: inkColor)),
      ),
      // 웹에서 새 비밀번호 자동 완성 힌트(newPassword)가 비밀번호 칸 입력을 막아, 가입 화면은 자동 완성 힌트를 달지 않는다
      child: AutofillGroup(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 12),
            const Text(
              '역할',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: subColor),
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _roleChoice('admin', '주차장 관리자', 'CCTV 영상을 올리고 피해자와 함께 후보를 확인합니다.'),
                const SizedBox(width: 12),
                _roleChoice('victim', '피해자', '내 차량과 파손 부위를 입력하고 사건 시각을 확인합니다.'),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              roleError ?? roleNotice,
              style: TextStyle(fontSize: 12.5, color: roleError != null ? failColor : noteColor, height: 1.4),
            ),
            const SizedBox(height: 12),
            _field(
              label: '아이디',
              controller: _id,
              error: _idError,
              help: '영문 소문자와 숫자 4~20자',
              maxLength: 20,
              onChanged: (_) => _idTaken = null,
            ),
            const SizedBox(height: 6),
            _field(
              label: '이름',
              controller: _name,
              error: _nameError,
              maxLength: 20,
            ),
            const SizedBox(height: 6),
            _field(
              label: '비밀번호',
              controller: _password,
              error: _passwordError,
              help: passwordHelp,
              obscure: !_showPassword,
              suffix: IconButton(
                icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
                tooltip: _showPassword ? '비밀번호 숨기기' : '비밀번호 보기',
                onPressed: () => setState(() => _showPassword = !_showPassword),
              ),
            ),
            const SizedBox(height: 6),
            _field(
              label: '비밀번호 확인',
              controller: _confirm,
              error: _confirmError,
              obscure: !_showConfirm,
              suffix: IconButton(
                icon: Icon(_showConfirm ? Icons.visibility_off : Icons.visibility),
                tooltip: _showConfirm ? '비밀번호 확인 숨기기' : '비밀번호 확인 보기',
                onPressed: () => setState(() => _showConfirm = !_showConfirm),
              ),
            ),
            if (serverError != null) ...[
              const SizedBox(height: 12),
              Text(serverError, style: const TextStyle(fontSize: 13, color: failColor)),
            ],
            const SizedBox(height: 24),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: _kakaoYellow, foregroundColor: _kakaoText),
              onPressed: _busy ? null : _submit,
              child: _busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: _kakaoText),
                    )
                  : const Text('카카오 인증하고 가입하기'),
            ),
            const SizedBox(height: 8),
            const Text(
              '카카오에서는 회원번호만 받습니다. 카카오 계정 하나로 계정 하나를 만들 수 있습니다.',
              style: TextStyle(fontSize: 12.5, color: noteColor, height: 1.4),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Text('이미 계정이 있으신가요?', style: TextStyle(fontSize: 14, color: subColor)),
                TextButton(onPressed: () => context.go('/login'), child: const Text('로그인')),
              ],
            ),
          ],
        ),
      ),
    );
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Image.asset('assets/images/logo.png', height: 56, semanticLabel: '서비스 로고'),
        const SizedBox(height: 24),
        const PageHeading(title: '카카오 인증으로 가입하세요', strong: '가입'),
      ],
    );
    return Scaffold(
      body: Stack(
        children: [
          const Positioned.fill(child: PageGlow()),
          Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(horizontal: narrow ? 16 : 96, vertical: 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1200),
                child: narrow
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [heading, const SizedBox(height: 32), form],
                      )
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(child: heading),
                          const SizedBox(width: 96),
                          SizedBox(width: 480, child: form),
                        ],
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
