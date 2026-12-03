import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/widgets/common.dart';
import '../info/info_motion.dart';

/// design_car 시안: 로그인 전 화면(시작·로그인·회원가입)의 무대.
/// 이용 안내 첫 화면처럼 천천히 움직이는 사진 + 왼쪽을 어둡게 + 빛망울을 깔고,
/// 왼쪽에 흰 제목([heading]), 오른쪽에 밝은 유리 카드에 담은 양식([form])을 둔다.
/// 둘 다 없으면(시작 화면) 가운데에 로딩 표시만 보인다.
class AuthStage extends StatelessWidget {
  const AuthStage({super.key, this.heading, this.form, this.formWidth = 440});

  final Widget? heading;
  final Widget? form;
  final double formWidth;

  @override
  Widget build(BuildContext context) {
    final narrow = isNarrow(context);
    final heading = this.heading;
    final form = this.form;
    final Widget content;
    if (heading == null || form == null) {
      content = const Center(child: CircularProgressIndicator(color: Colors.white));
    } else {
      final card = Container(
        padding: EdgeInsets.all(narrow ? 24 : 36),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: Colors.white),
          boxShadow: [
            BoxShadow(color: Colors.black.withValues(alpha: 0.28), blurRadius: 48, offset: const Offset(0, 20)),
          ],
        ),
        child: form,
      );
      content = Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(horizontal: narrow ? 16 : 96, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1200),
            child: narrow
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [heading, const SizedBox(height: 28), card],
                  )
                : Row(
                    children: [
                      Expanded(child: heading),
                      const SizedBox(width: 80),
                      SizedBox(width: formWidth, child: card),
                    ],
                  ),
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          const Positioned.fill(
            child: RepaintBoundary(child: ClipRect(child: DriftingPhoto())),
          ),
          // 왼쪽 제목이 잘 읽히도록 왼쪽·아래를 어둡게
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      Colors.black.withValues(alpha: 0.78),
                      Colors.black.withValues(alpha: 0.40),
                      Colors.black.withValues(alpha: 0.25),
                    ],
                    stops: const [0, 0.55, 1],
                  ),
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: RepaintBoundary(
              child: IgnorePointer(
                child: Ambient(
                  period: const Duration(seconds: 40),
                  builder: (_, t, _) => CustomPaint(painter: BokehPainter(t)),
                ),
              ),
            ),
          ),
          content,
        ],
      ),
    );
  }
}

/// 사진 위 흰 제목. [strong] 부분만 굵게, 나머지는 얇게 (이용 안내 첫 화면과 같은 느낌).
class AuthHeading extends StatelessWidget {
  const AuthHeading({super.key, required this.title, required this.strong});

  final String title;
  final String strong;

  @override
  Widget build(BuildContext context) {
    final narrow = isNarrow(context);
    final size = narrow ? 34.0 : 56.0;
    final at = title.indexOf(strong);
    TextStyle style(FontWeight w) =>
        TextStyle(fontSize: size, fontWeight: w, color: picTextColor, height: 1.2, letterSpacing: -size * 0.03);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(color: picAccentColor, borderRadius: BorderRadius.circular(pillRadius)),
          child: const Text(
            'CCTV',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Colors.white, letterSpacing: 0.4),
          ),
        ),
        const SizedBox(height: 20),
        Text.rich(
          at < 0
              ? TextSpan(text: title, style: style(FontWeight.w700))
              : TextSpan(
                  children: [
                    TextSpan(text: title.substring(0, at), style: style(FontWeight.w300)),
                    TextSpan(text: strong, style: style(FontWeight.w700)),
                    TextSpan(text: title.substring(at + strong.length), style: style(FontWeight.w300)),
                  ],
                ),
        ),
        const SizedBox(height: 16),
        Text('주차장 CCTV 물피도주 후보 구간 선별 서비스', style: TextStyle(fontSize: 15, color: picTextColor.withValues(alpha: 0.8))),
      ],
    );
  }
}
