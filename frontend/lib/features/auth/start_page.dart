import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api.dart';
import '../../core/api/api_error.dart';
import '../../core/browser/browser.dart';
import '../../core/push.dart';
import '../../core/widgets/common.dart';
import 'signup_rules.dart';

/// 앱이 처음 열릴 때 3번으로 로그인 여부를 본다. 200이면 목록, 401이면 로그인 (07장 2.1).
class StartPage extends ConsumerStatefulWidget {
  const StartPage({super.key});

  @override
  ConsumerState<StartPage> createState() => _StartPageState();
}

class _StartPageState extends ConsumerState<StartPage> {
  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    var loggedIn = false;
    var welcome = false;
    try {
      final me = await ref.read(apiProvider).me();
      loggedIn = true;
      // 카카오 가입을 마치고 돌아왔으면 이용 안내에서 환영 창을 띄운다. 표시는 한 번 쓰고 지운다 (D-371)
      final browser = ref.read(browserProvider);
      final saved = browser.readLocal(signupPendingKey);
      welcome = isFreshSignup(saved, me.loginId, DateTime.now());
      if (saved != null && saved.isNotEmpty) browser.writeLocal(signupPendingKey, '');
    } on ApiException {
      loggedIn = false;
    }
    // 카카오 가입 뒤 처음 열리거나 다시 접속했을 때, 이미 허용한 브라우저면 구독을 이 세션에 묶는다 (D-358)
    if (loggedIn) ref.read(pushProvider.notifier).sync();
    if (mounted) redirectTo(context, !loggedIn ? '/login' : (welcome ? '/info?welcome=1' : '/info'));
  }

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: CircularProgressIndicator()));
}
