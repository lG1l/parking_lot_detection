import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/widgets/common.dart';
import '../info/info_motion.dart';

/// design_car 시안: 로그인 전 화면(시작·로그인·회원가입)의 무대.
/// 이용 안내 첫 화면처럼 천천히 움직이는 사진 + 왼쪽을 어둡게 + 빛망울을 깔고,
/// 왼쪽에 흰 제목([heading]), 오른쪽에 어두운 유리 카드에 담은 양식([form])을 둔다.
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
      // design_car: 어두운 유리 카드 (다른 화면과 같은 [DarkGlass])
      final card = RiseIn(
        delay: const Duration(milliseconds: 120),
        child: DarkGlass(radius: 28, tint: 0.07, padding: EdgeInsets.all(narrow ? 24 : 36), child: form),
      );
      content = Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(horizontal: narrow ? 16 : 96, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1200),
            child: narrow
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      RiseIn(child: heading),
                      const SizedBox(height: 28),
                      card,
                    ],
                  )
                : Row(
                    children: [
                      Expanded(child: RiseIn(child: heading)),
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
          child: const WordText(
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
        WordText(
          '주차장 CCTV 물피도주 후보 구간 선별 서비스',
          style: TextStyle(fontSize: 15, color: picTextColor.withValues(alpha: 0.8)),
        ),
      ],
    );
  }
}

/// design_car: 유리 카드 맨 위 머리. 빛나는 아이콘 + 큰 제목 + 작은 설명.
class AuthCardHeader extends StatelessWidget {
  const AuthCardHeader({super.key, required this.icon, required this.title, required this.subtitle});

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      DialogBadge(icon, color: pointColor),
      const SizedBox(height: 18),
      WordText(
        title,
        style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: inkColor, height: 1.25),
      ),
      const SizedBox(height: 6),
      WordText(subtitle, style: const TextStyle(fontSize: 14, color: subColor, height: 1.5)),
    ],
  );
}

/// design_car: 위에 작은 이름, 아래 아이콘이 달린 둥근 유리 입력칸.
/// 포커스면 분홍 테두리·빛, [error]면 빨간 테두리와 아래 문구. 바깥에서 준 [focusNode]를 쓴다.
class AuthField extends StatefulWidget {
  const AuthField({
    super.key,
    required this.label,
    required this.icon,
    required this.controller,
    this.focusNode,
    this.error,
    this.help,
    this.maxLength,
    this.hint,
    this.obscure = false,
    this.suffix,
    this.autofillHints,
    this.textInputAction,
    this.onChanged,
    this.onSubmitted,
    this.onEditingComplete,
  });

  final String label;
  final IconData icon;
  final TextEditingController controller;
  final FocusNode? focusNode;
  final String? error;

  /// 에러가 없을 때 칸 아래에 보이는 작은 도움말.
  final String? help;
  final int? maxLength;
  final String? hint;
  final bool obscure;
  final Widget? suffix;
  final Iterable<String>? autofillHints;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onEditingComplete;

  @override
  State<AuthField> createState() => _AuthFieldState();
}

class _AuthFieldState extends State<AuthField> {
  FocusNode? _own;
  FocusNode get _focus => widget.focusNode ?? (_own ??= FocusNode());

  void _refresh() => setState(() {});

  @override
  void initState() {
    super.initState();
    _focus.addListener(_refresh);
  }

  @override
  void dispose() {
    _focus.removeListener(_refresh);
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final error = widget.error;
    final focused = _focus.hasFocus;
    final border = error != null ? failColor : (focused ? focusLineColor : const Color(0x2EFFFFFF));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        WordText(
          widget.label,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: subColor, letterSpacing: 0.3),
        ),
        AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: EdgeInsets.only(left: 16, right: widget.suffix == null ? 16 : 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            color: focused ? const Color(0x14FFFFFF) : const Color(0x0DFFFFFF),
            border: Border.all(color: border, width: focused || error != null ? 1.5 : 1),
            boxShadow: focused ? const [BoxShadow(color: Color(0x33C92A85), blurRadius: 16)] : null,
          ),
          child: Row(
            spacing: 12,
            children: [
              Icon(widget.icon, size: 20, color: focused ? pointColor : noteColor),
              Expanded(
                child: TextField(
                  controller: widget.controller,
                  focusNode: _focus,
                  maxLength: widget.maxLength,
                  obscureText: widget.obscure,
                  autofillHints: widget.autofillHints,
                  textInputAction: widget.textInputAction,
                  style: const TextStyle(fontSize: 16, color: inkColor),
                  decoration: InputDecoration(
                    hintText: widget.hint,
                    counterText: '',
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    filled: false,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                  onChanged: widget.onChanged,
                  onSubmitted: widget.onSubmitted,
                  onEditingComplete: widget.onEditingComplete,
                ),
              ),
              ?widget.suffix,
            ],
          ),
        ),
        if (error != null)
          Row(
            spacing: 6,
            children: [
              const Icon(Icons.error_outline_rounded, size: 15, color: failColor),
              Expanded(
                child: WordText(error, style: const TextStyle(fontSize: 13, color: failColor)),
              ),
            ],
          )
        else if (widget.help case final h?)
          WordText(h, style: const TextStyle(fontSize: 12.5, color: noteColor, height: 1.4)),
      ],
    );
  }
}
