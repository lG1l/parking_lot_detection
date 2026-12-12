import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../features/info/info_motion.dart' show DriftingPhoto;
import '../api/api.dart';
import '../api/api_error.dart';
import '../session.dart';

/// 데모에서 백엔드로 보내야 하는 버튼을 눌렀을 때 팝업을 띄울지.
/// 데모 화면 흐름을 끊어서 기본은 끈다. 어느 버튼이 백엔드를 부르는지 보고 싶을 때만 `!useBackend`(core/config.dart)로 켠다.
final backendNoticeProvider = Provider<bool>((ref) => false);

/// 백엔드 연결 필요: 데모에서는 "눌렀다" 팝업을 한 번 띄운다. 닫으면 성공한 것처럼 이어 간다.
/// USE_BACKEND=true면 아무것도 하지 않는다.
Future<void> backendNotice(BuildContext context, WidgetRef ref, String action) async {
  if (!ref.read(backendNoticeProvider)) return;
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: WordText('[$action] 버튼을 눌렀습니다'),
      content: const WordText('백엔드 연결 필요 — 지금은 서버에 보내지 않고 예시 데이터로 다음 화면을 보여줍니다.'),
      actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const WordText('확인'))],
    ),
  );
}

/// 사용자가 누르지 않았는데 앱이 다른 화면으로 보내는 이동. 브라우저 기록을 새로 쌓지 않고
/// 지금 기록을 바꿔, 뒤로 가기가 사용자가 연 이전 화면으로 가게 한다 (D-185).
void redirectTo(BuildContext context, String path) => Router.neglect(context, () => context.go(path));

/// 로그아웃(2번)하고 로그인 화면으로 간다. 로그아웃은 [설정]의 보안 설정에만 있다 (D-291).
Future<void> logout(BuildContext context, WidgetRef ref) async {
  // 백엔드 연결 필요: 2번 로그아웃
  await backendNotice(context, ref, '로그아웃');
  try {
    await ref.read(apiProvider).logout();
  } on ApiException {
    // 로그아웃은 실패해도 로그인 화면으로 간다
  }
  refreshSession(ref, account: true);
  if (context.mounted) redirectTo(context, '/login');
}

/// 에러 문구를 스낵바로 보인다 (07장 3.1).
void showMessage(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: WordText(message)));
}

/// 모든 화면에 공통인 에러 처리. 문구를 보이고, 화면을 옮겨야 하면 옮긴다.
/// 옮겼으면 true. false면 부른 화면이 code에 맞게 다시 그린다 (07장 3.1).
bool handleCommonError(BuildContext context, Object error) {
  final code = error is ApiException ? error.code : 'INTERNAL_ERROR';
  showMessage(context, errorMessage(code));
  switch (code) {
    case 'UNAUTHENTICATED':
      redirectTo(context, '/login');
      return true;
    case 'VIDEO_NOT_FOUND' || 'CASE_NOT_FOUND' || 'ROLE_NOT_ALLOWED':
      redirectTo(context, '/videos');
      return true;
  }
  return false;
}

String errorCode(Object error) => error is ApiException ? error.code : 'INTERNAL_ERROR';

/// 되돌릴 수 없는 동작 전 확인창. 확인하면 true.
Future<bool> confirm(
  BuildContext context,
  String message, {
  required String okLabel,
  String cancelLabel = '취소',
  String? title,
  Widget? content, // 글자 크기를 섞어 보여야 할 때 message 대신 쓴다
}) async {
  // 지우기·떠나기처럼 되돌릴 수 없는 동작은 빨간 경고, 그 밖은 분홍 물음표 아이콘을 위에 둔다
  final danger = okLabel.contains('삭제') || okLabel.contains('떠나') || okLabel.contains('나가');
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      icon: DialogBadge(
        danger ? Icons.warning_amber_rounded : Icons.help_outline_rounded,
        color: danger ? failColor : pointColor,
      ),
      title: title == null ? null : WordText(title, textAlign: TextAlign.center),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 392),
        child: content ?? WordText(message, textAlign: TextAlign.center),
      ),
      actionsAlignment: MainAxisAlignment.center,
      actions: [
        OutlinedButton(onPressed: () => Navigator.pop(context, false), child: WordText(cancelLabel)),
        FilledButton(
          style: danger ? FilledButton.styleFrom(backgroundColor: dangerColor) : null,
          onPressed: () => Navigator.pop(context, true),
          child: WordText(okLabel),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// 한글 문장이 띄어쓰기에서만 줄을 바꾸게 한다. 한글은 글자마다 줄이 바뀔 수 있어("다시 시 / 도")
/// 한 단어 안의 글자 사이에 줄바꿈 금지 문자(U+2060)를 끼운다. 보이는 글자는 그대로다.
///
/// 글자는 코드 단위가 아니라 보이는 글자([String.characters]) 단위로 나눈다. 코드 단위로 나누면
/// 이모지처럼 두 칸짜리 문자가 반으로 쪼개진다. 맥이 자모로 풀어 쓴 한글은 먼저 완성형으로 합친다([composeHangul]).
String keepWords(String text) => composeHangul(text).split(' ').map((w) => w.characters.join('\u2060')).join(' ');

/// 자모로 풀어 쓴 한글(NFD, 맥 파일 이름 "ㅌ+ㅔ+ㅅ+ㅡ…")을 완성형 글자(NFC)로 합친다. 한글 밖의 글자는 그대로 둔다.
/// 맥에서 고른 파일의 이름이 이렇게 오고, 그대로 그리면 글자가 자모로 흩어져 보인다.
String composeHangul(String text) {
  bool isL(int c) => c >= 0x1100 && c <= 0x1112; // 첫소리
  bool isV(int c) => c >= 0x1161 && c <= 0x1175; // 가운뎃소리
  bool isT(int c) => c >= 0x11A8 && c <= 0x11C2; // 끝소리
  bool isLV(int c) => c >= 0xAC00 && c <= 0xD7A3 && (c - 0xAC00) % 28 == 0; // 받침 없는 완성형
  final runes = text.runes.toList();
  if (!runes.any((c) => isV(c) || isT(c))) return text;
  final out = StringBuffer();
  for (var i = 0; i < runes.length; i++) {
    var c = runes[i];
    if (isL(c) && i + 1 < runes.length && isV(runes[i + 1])) {
      c = 0xAC00 + ((c - 0x1100) * 21 + (runes[i + 1] - 0x1161)) * 28;
      i++;
    }
    if (isLV(c) && i + 1 < runes.length && isT(runes[i + 1])) {
      c += runes[i + 1] - 0x11A7;
      i++;
    }
    out.writeCharCode(c);
  }
  return out.toString();
}

/// [keepWords]로 바꾼 글자를 원래 문장으로 (테스트에서 문장을 찾을 때).
String plainWords(String text) => text.replaceAll('\u2060', '');

/// [Text]와 같지만 한글 문장을 띄어쓰기에서만 줄바꿈한다 ([keepWords]). 화면의 글자는 이것으로 쓴다.
/// 화면 읽기 프로그램에는 원래 문장을 그대로 읽힌다.
class WordText extends StatelessWidget {
  const WordText(this.data, {super.key, this.style, this.textAlign, this.maxLines, this.overflow, this.softWrap});

  final String data;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;
  final bool? softWrap;

  @override
  Widget build(BuildContext context) => Text(
    keepWords(data),
    style: style,
    textAlign: textAlign,
    maxLines: maxLines,
    overflow: overflow,
    softWrap: softWrap,
    semanticsLabel: data,
  );
}

/// 확인창 맨 위 빛나는 동그라미 아이콘 (design_car).
class DialogBadge extends StatelessWidget {
  const DialogBadge(this.icon, {super.key, this.color = pointColor});

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 56,
    height: 56,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: RadialGradient(colors: [color.withValues(alpha: 0.32), color.withValues(alpha: 0.06)]),
      border: Border.all(color: color.withValues(alpha: 0.55), width: 1.5),
      boxShadow: [BoxShadow(color: color.withValues(alpha: 0.3), blurRadius: 22)],
    ),
    child: Icon(icon, size: 26, color: color),
  );
}

/// 창 폭이 이보다 좁으면 여백·글자를 줄이고 줄을 접는다.
const narrowWidth = 720.0;

bool isNarrow(BuildContext context) => MediaQuery.sizeOf(context).width < narrowWidth;

/// 이 폭보다 좁으면 상단 바 가운데 메뉴가 넘치지 않게 줄여 보인다. 메뉴가 4개(관리자는 5개)라 넓은 배치는 이 폭부터 쓴다 (D-236, D-243, D-291).
const topBarWideWidth = 1000.0;

/// 상단 바 가운데 메뉴 (D-190, D-211). [link]는 관리자 계정에만 있고, [notifications]는 두 계정에 있다 (D-233, D-243).
/// [settings]는 마이페이지와 환경설정을 합친 [설정]이다 (D-291).
enum NavItem { info, videos, link, notifications, settings }

/// 화면 공통 틀. PC 브라우저 기준이라 가운데 최대 폭을 둔다.
/// 상단 바는 왼쪽 로고 · 가운데 메뉴 · 오른쪽 "관리자 계정"(관리자만)이고, 화면 제목은 본문 맨 위에 둔다 (D-190).
/// 로그아웃은 상단 바에 두지 않고 [설정]에 둔다 (D-291).
/// 메뉴는 두 계정 모두 [Info.]·[사건 목록]·[채팅]·[설정]이고, 관리자 계정은 [사건 관계자 연결]이 더 있다 (D-211, D-243, D-291, D-297).
class PageFrame extends StatelessWidget {
  const PageFrame({
    super.key,
    this.title,
    this.eyebrow,
    this.eyebrowNotes = const [],
    required this.child,
    this.actions = const [],
    this.maxWidth = 1200,
    this.current,
    this.canLeave,
    this.scrollBody = true,
    this.titleStrong,
    this.stage = false,
    this.rollingNumber = false,
  });

  /// design_venom 시안: 본문을 좌우 여백·최대 폭 없이 창 끝까지 펴고 바탕을 [venomNightColor]로 칠한다.
  /// 상단 바는 본문 위에 뜨고 메뉴를 흰 유리 알약에 담아 밝은·어두운 구역 어디서나 읽히게 한다.
  /// 본문이 스스로 폭과 위쪽 여백을 정한다 (이용 안내).
  final bool stage;

  /// 본문 맨 위 제목. 없으면 두지 않는다.
  final String? title;

  /// 제목 위 작은 글자 (예: "후보 확인"). [eyebrowNotes]는 그 오른쪽에 `|`로 잇는 안내
  /// (예: "피해자 victim02", "2026-10-17 23:59까지 열람 가능").
  final String? eyebrow;
  final List<String> eyebrowNotes;

  final Widget child;

  /// 제목 줄 오른쪽 버튼 (예: [새로고침]).
  final List<Widget> actions;
  final double maxWidth;

  /// 상단 바 메뉴에서 굵게 보일 항목. 없으면 둘 다 보통 굵기.
  final NavItem? current;

  /// 상단 바로 화면을 떠나기 전에 묻는다. false면 머문다 (입력 화면의 저장 안 한 입력).
  final Future<bool> Function()? canLeave;

  /// false면 본문 전체를 스크롤하지 않고 창 높이에 맞춘다. [child]가 남은 높이를 채우고 스크롤할 곳을 스스로 정한다
  /// (알림 화면).
  final bool scrollBody;

  /// [title] 안에서 굵게 보일 부분 (예: "사건 12건"의 "12"). 없으면 제목 전체를 굵게 둔다 (D-305).
  final String? titleStrong;

  /// 제목 안 첫 숫자(예: "사건 12건"의 12)를 숫자가 굴러가며 바뀌는 [RollingNumber]로 보인다.
  final bool rollingNumber;

  @override
  Widget build(BuildContext context) {
    final side = isNarrow(context) ? 16.0 : 40.0;
    final Widget body;
    if (!scrollBody) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _TopBar(current: current, canLeave: canLeave, dark: true),
          Expanded(
            child: Padding(
              padding: EdgeInsets.fromLTRB(side, _bodyTop, side, 24),
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxWidth),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (title != null || eyebrow != null) ...[RiseIn(child: _heading()), const SizedBox(height: 16)],
                      Expanded(
                        child: RiseIn(delay: const Duration(milliseconds: 90), child: child),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!stage) _TopBar(current: current, canLeave: canLeave, dark: true),
          Expanded(
            child: SingleChildScrollView(
              padding: stage ? EdgeInsets.zero : EdgeInsets.fromLTRB(side, _bodyTop, side, 40),
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: stage ? double.infinity : maxWidth),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (title != null || eyebrow != null) ...[RiseIn(child: _heading()), const SizedBox(height: 16)],
                      // 이용 안내(stage)는 스스로 장면을 움직이므로 본문 전체를 올리지 않는다
                      if (stage) child else RiseIn(delay: const Duration(milliseconds: 90), child: child),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }
    // 맨 뒤에 바탕 사진(PageGlow)이 깔린다. 이용 안내(stage)는 밝은 구역이 있어 예전 밝은 테마를 쓴다
    final scaffold = Scaffold(
      backgroundColor: stage ? venomNightColor : null,
      body: Stack(
        children: [
          if (!stage) const Positioned.fill(child: PageGlow()),
          body,
          if (stage)
            Positioned(
              left: 0,
              top: 0,
              right: 0,
              child: _TopBar(current: current, canLeave: canLeave, glass: true),
            ),
        ],
      ),
    );
    return stage ? Theme(data: appLightTheme, child: scaffold) : scaffold;
  }

  Widget _heading() => PageHeading(
    title: title,
    kicker: eyebrow,
    notes: eyebrowNotes,
    strong: titleStrong,
    actions: actions,
    rollingNumber: rollingNumber,
  );
}

/// 화면이 열릴 때 아래에서 스르륵 떠오르며 나타난다 (design_car, 레퍼런스 design_reference/stacker.mp4).
/// [delay]만큼 기다렸다가 0.65초 동안 24px 아래에서 제자리로 올라오며 선명해진다.
/// 여러 요소에 [delay]를 조금씩 늘려 주면 차례로 쌓이듯 올라온다. "동작 줄이기"가 켜져 있으면 바로 보인다.
class RiseIn extends StatefulWidget {
  const RiseIn({super.key, required this.child, this.delay = Duration.zero});

  final Widget child;
  final Duration delay;

  /// 목록 [index]번째 줄의 기다림. 앞쪽 몇 줄만 차례로 올라오고 그 뒤 줄은 함께 올라온다.
  static Duration stagger(int index, {int base = 120, int step = 45, int maxSteps = 8}) =>
      Duration(milliseconds: base + step * (index < maxSteps ? index : maxSteps));

  @override
  State<RiseIn> createState() => _RiseInState();
}

class _RiseInState extends State<RiseIn> with SingleTickerProviderStateMixin {
  static const _rise = Duration(milliseconds: 650);
  late final _c = AnimationController(vsync: this, duration: widget.delay + _rise);
  late final Animation<double> _t = CurvedAnimation(
    parent: _c,
    curve: Interval(widget.delay.inMilliseconds / (widget.delay + _rise).inMilliseconds, 1, curve: Curves.easeOutCubic),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _c.value = 1;
    } else if (_c.isDismissed) {
      _c.forward();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _t,
    builder: (context, child) => Opacity(
      opacity: _t.value,
      child: Transform.translate(offset: Offset(0, 24 * (1 - _t.value)), child: child),
    ),
    child: widget.child,
  );
}

/// 숫자가 자리마다 세로로 굴러가며 바뀐다 (롤링 넘버, design_car).
/// 처음 보일 때는 0에서 굴러 올라오고, 값이 바뀌면 지금 숫자에서 새 숫자로 굴러간다.
/// 오른쪽 자리일수록 조금 늦게 멈춰 차례로 맞춰지는 느낌을 준다. "동작 줄이기"가 켜져 있으면 바로 바뀐다.
class RollingNumber extends StatelessWidget {
  const RollingNumber(this.value, {super.key, required this.style});

  final int value;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final digits = value.abs().toString().split('').map(int.parse).toList();
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    // 칸 크기를 실제로 그리는 글꼴(테마의 GmarketSans)로 재야 숫자끼리 겹치지 않는다
    final s = DefaultTextStyle.of(context).style
        .merge(style)
        .copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    final painter = TextPainter(
      text: TextSpan(text: '0', style: s),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final w = painter.width.ceilToDouble() + 1; // 반올림 오차로 옆 숫자에 붙지 않게 1px 여유
    final h = painter.height.ceilToDouble();
    final baseline = painter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    painter.dispose();
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        if (value < 0) WordText('-', style: s),
        // 숫자만 따로 다시 그려 화면 나머지(유리·바탕)를 함께 다시 그리지 않게 한다
        for (final (i, d) in digits.indexed)
          // 오른쪽 끝 자리부터 세어 키를 준다. 자릿수가 바뀌어도 같은 자리끼리 이어서 굴러간다
          _Baseline(
            key: ValueKey(digits.length - i),
            baseline: baseline,
            child: RepaintBoundary(
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: d.toDouble()),
                // 제목이 떠오르는 동안(약 0.4초)은 기다렸다가 굴러, 굴러가는 모습이 묻히지 않게 한다
                duration: reduce ? Duration.zero : Duration(milliseconds: 1500 + 150 * i),
                curve: const Interval(0.28, 1, curve: Curves.easeOutCubic),
                builder: (context, v, _) => SizedBox(
                  width: w,
                  height: h,
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.topCenter,
                      maxHeight: h * 10,
                      child: Transform.translate(
                        offset: Offset(0, -v * h),
                        child: Column(
                          children: [
                            for (var n = 0; n < 10; n++)
                              SizedBox(
                                height: h,
                                child: Center(child: WordText('$n', style: s, maxLines: 1, softWrap: false)),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 자식의 글자 기준선을 [baseline]으로 알려 Row의 기준선 맞춤에 끼게 한다.
class _Baseline extends SingleChildRenderObjectWidget {
  const _Baseline({super.key, required this.baseline, super.child});

  final double baseline;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderBaseline(baseline);

  @override
  void updateRenderObject(BuildContext context, _RenderBaseline renderObject) => renderObject.baseline = baseline;
}

class _RenderBaseline extends RenderProxyBox {
  _RenderBaseline(this.baseline);

  double baseline;

  @override
  double? computeDistanceToActualBaseline(TextBaseline type) => baseline;
}

/// 유리 판의 진한 반투명 바탕.
const _glassBase = Color(0x8C16141A);

/// 어두운 바탕 위의 유리 판 (design_car). 흰색을 아주 옅게 깔고 뒤를 흐려, 감싸되 바탕과 어울리게 한다.
/// 안 글자는 밝은 글자([picTextColor]·[picSubColor])로 쓴다.
class DarkGlass extends StatelessWidget {
  const DarkGlass({super.key, required this.child, this.radius = 18, this.padding, this.tint = 0.06});

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry? padding;

  /// 흰색을 까는 정도 (0~1).
  final double tint;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    // 뒤를 흐리는 BackdropFilter는 움직이는 바탕 위에서 매 프레임 다시 계산해 무거워서 빼고,
    // 진한 반투명 판(어두운 바탕 55%) 위에 흰색을 옅게 얹어 대신한다
    return Container(
      padding: padding,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: r,
        color: Color.alphaBlend(Colors.white.withValues(alpha: tint), _glassBase),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
  }
}

/// 화면 바탕. design_car: 이용 안내의 밤 주차장 사진(info_bg.jpg)을 아주 어둡게 덮고,
/// 몇 군데만 어둠을 옅게 걷어 그 자리에서 사진 불빛이 비치게 한다. 사진만 이용 안내처럼 천천히 움직이고 막은 그대로다.
class PageGlow extends StatelessWidget {
  const PageGlow({super.key});

  /// 어둠을 걷어 낼 자리: (가운데, 반지름, 걷어 내는 정도 0~1).
  static const _spots = [
    (Alignment(0.65, -0.55), 0.55, 0.55),
    (Alignment(-0.85, 0.35), 0.45, 0.40),
    (Alignment(0.15, 1.05), 0.50, 0.35),
    (Alignment(-0.3, -1.0), 0.35, 0.30),
  ];

  @override
  Widget build(BuildContext context) {
    // 어두운 막. 자리마다 dstOut 마스크로 막을 옅게 지워 아래 사진이 비친다
    Widget veil = const ColoredBox(color: Color(0xF00D0B12)); // 약 94%
    for (final (center, radius, strength) in _spots) {
      veil = ShaderMask(
        blendMode: BlendMode.dstOut,
        shaderCallback: (rect) => RadialGradient(
          center: center,
          radius: radius,
          colors: [
            Colors.black.withValues(alpha: strength),
            Colors.black.withValues(alpha: 0),
          ],
        ).createShader(rect),
        child: veil,
      );
    }
    return IgnorePointer(
      child: ExcludeSemantics(
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 이용 안내와 같은 사진·움직임: 30초마다 아주 천천히 확대·이동한다 (빛망울은 넣지 않는다)
            const DriftingPhoto(),
            veil,
            // 아주 옅은 분홍 기운을 한쪽에만 얹어 앱 색과 잇는다
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment(0.9, 0.8),
                  radius: 0.9,
                  colors: [Color(0x26C92A85), Color(0x00C92A85)],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 본문 머리: 작은 소제목(있을 때만) + 큰 제목 (캔버스 새 컨셉, D-305). 글자는 07장 그대로 호출하는 쪽이 넘긴다.
/// [strong]이 제목 안에 있으면 그 부분만 굵게 하고 나머지는 얇게 쓴다. 없으면 제목 전체를 굵게 둔다.
class PageHeading extends StatelessWidget {
  const PageHeading({
    super.key,
    this.title,
    this.kicker,
    this.notes = const [],
    this.strong,
    this.actions = const [],
    this.titleSize,
    this.rollingNumber = false,
  });

  final String? title;
  final String? kicker;

  /// 소제목 오른쪽에 `|`로 잇는 안내.
  final List<String> notes;
  final String? strong;

  /// 제목 줄 오른쪽 버튼.
  final List<Widget> actions;

  /// 넓은 화면의 제목 글자 크기. 문장이 긴 제목(입력 단계 안내)은 줄이 바뀌어 아래 화면이 밀리지 않게 작게 쓴다.
  final double? titleSize;

  /// 제목 안 첫 숫자를 [RollingNumber]로 보인다.
  final bool rollingNumber;

  /// 숫자 앞 글자 · 굴러가는 숫자 · 숫자 뒤 글자를 한 줄에 글자 기준선을 맞춰 놓는다.
  Widget _rollingTitle(String title, TextStyle style) {
    final m = RegExp(r'\d+').firstMatch(title)!;
    return Semantics(
      label: title,
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            if (m.start > 0) WordText(title.substring(0, m.start), style: style),
            RollingNumber(int.parse(m.group(0)!), style: style),
            if (m.end < title.length) WordText(title.substring(m.end), style: style),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = this.title;
    final kicker = this.kicker;
    final size = isNarrow(context) ? 34.0 : (titleSize ?? 56.0);
    TextStyle style(FontWeight w) => TextStyle(
      fontSize: size,
      fontWeight: w,
      color: picTextColor,
      height: 1.15,
      letterSpacing: 0,
    ); // 어두운 바탕 위 (design_car)
    Widget titleText(String title) {
      final strong = this.strong;
      final at = strong == null ? -1 : title.indexOf(strong);
      if (strong == null || at < 0) return WordText(title, style: style(FontWeight.w600));
      return Text.rich(
        TextSpan(
          style: style(FontWeight.w300),
          children: [
            TextSpan(text: title.substring(0, at)),
            TextSpan(text: strong, style: style(FontWeight.w800)),
            TextSpan(text: title.substring(at + strong.length)),
          ],
        ),
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (kicker != null) ...[
                Wrap(
                  spacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    WordText(kicker, style: kickerStyle.copyWith(color: picSubColor)),
                    for (final note in notes) ...[
                      const WordText('|', style: TextStyle(fontSize: 13, color: picSubColor)),
                      WordText(note, style: const TextStyle(fontSize: 13, color: picSubColor)),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
              ],
              if (title != null)
                if (rollingNumber && RegExp(r'\d+').hasMatch(title))
                  // 숫자가 칸마다 따로 그려지므로 읽는 프로그램에는 제목 한 줄로 읽힌다
                  Semantics(label: title, excludeSemantics: true, child: _rollingTitle(title, style(FontWeight.w600)))
                else
                  titleText(title),
            ],
          ),
        ),
        for (final a in actions) ...[const SizedBox(width: 12), a],
      ],
    );
  }
}

/// 작은 소제목 글자 (캔버스 `.k`: 13px 600, 자간 0.08em).
const kickerStyle = TextStyle(fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: 1.04, color: subColor);

/// 화면 안 작은 제목 글자 (26px). 본문 머리의 큰 제목은 [PageHeading].
const pageTitleStyle = TextStyle(fontSize: 26, fontWeight: FontWeight.w600, color: inkColor, height: 1.35);

const _barHeight = 96.0; // 넓은 화면. 좁은 화면은 _narrowBarHeight
const _narrowBarHeight = 72.0;

/// 지금 창 폭에서 상단 바 높이.
double topBarHeight(BuildContext context) =>
    MediaQuery.sizeOf(context).width < topBarWideWidth ? _narrowBarHeight : _barHeight;

/// 상단 바와 본문 첫 줄(제목 위 작은 글자, 입력 단계 표시줄 등) 사이 간격. 모든 화면이 같다 (D-190).
const _bodyTop = 8.0;
const _barPadding = EdgeInsets.symmetric(horizontal: 40);

class _TopBar extends ConsumerWidget {
  const _TopBar({this.current, this.canLeave, this.glass = true, this.dark = false}); // design_car: 모든 화면에서 유리 메뉴

  /// 어두운 사진 바탕 화면: 흰 유리 대신 어두운 유리에 밝은 글자 (이용 안내처럼 밝은 구역이 있는 화면은 false).
  final bool dark;

  final NavItem? current;
  final Future<bool> Function()? canLeave;

  /// 로고·메뉴·"관리자 계정"을 흰 유리 바탕에 담는다. 바탕이 밝든 어둡든 읽힌다 (design_venom 시안).
  final bool glass;

  Future<void> _leave(BuildContext context, VoidCallback go) async {
    final ask = canLeave;
    if (ask != null && !await ask()) return;
    if (context.mounted) go();
  }

  /// [glass]면 흰 반투명 유리에 담는다. [round]면 동그랗게 (로고).
  Widget _glassed(Widget child, {bool round = false}) {
    if (!glass) return child;
    final radius = BorderRadius.circular(round ? 999 : pillRadius);
    // 흐림 없이 진한 반투명 판으로 (DarkGlass와 같은 이유). 밝은 쪽은 흐림이 없는 만큼 흰색을 더 진하게
    return Container(
      padding: round ? const EdgeInsets.all(6) : const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      decoration: BoxDecoration(
        borderRadius: radius,
        color: dark
            ? Color.alphaBlend(Colors.white.withValues(alpha: 0.07), _glassBase)
            : Colors.white.withValues(alpha: 0.86),
        border: Border.all(color: Colors.white.withValues(alpha: dark ? 0.14 : 0.9)),
      ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(meProvider).value;
    final admin = me?.isAdmin ?? false;
    // 피해자는 대기 중인 초대 수, 관리자는 할 일 수. 못 읽으면 배지를 두지 않는다 (D-233, D-243)
    final badgeCount = me == null ? 0 : ref.watch(notificationBadgeProvider).value ?? 0;
    Widget menu(NavItem item, String label, String path, {int badge = 0}) {
      final selected = item == current;
      return Semantics(
        selected: selected,
        child: TextButton(
          onPressed: () => _leave(context, () {
            ref.invalidate(notificationBadgeProvider); // 화면을 옮길 때 배지 수를 다시 센다 (D-233, D-243)
            context.go(path);
          }),
          style: TextButton.styleFrom(
            foregroundColor: dark
                ? (selected ? picAccentLightColor : picSubColor)
                : (selected ? lightPointColor : lightSubColor),
            shape: const StadiumBorder(),
            // 지금 화면만 굵게 (캔버스 700 → 가까운 800, D-305)
            textStyle: TextStyle(
              fontFamily: appFontFamily,
              fontSize: 16,
              fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
            ),
          ),
          child: Badge.count(
            count: badge,
            isLabelVisible: badge > 0,
            offset: const Offset(12, -6),
            child: WordText(label),
          ),
        ),
      );
    }

    final narrow = isNarrow(context);
    final nav = _SlidingNav(
      current: current,
      dark: dark,
      spacing: narrow ? 4 : 32,
      items: [
        // 메뉴 이름은 와이어프레임 캔버스를 따른다 (D-237)
        if (me != null) (NavItem.info, menu(NavItem.info, 'Info.', '/info')),
        (NavItem.videos, menu(NavItem.videos, '사건 목록', '/videos')),
        if (admin) (NavItem.link, menu(NavItem.link, '사건 관계자 연결', '/cases/new')),
        if (me != null) (NavItem.notifications, menu(NavItem.notifications, '채팅', '/notifications', badge: badgeCount)),
        if (me != null) (NavItem.settings, menu(NavItem.settings, '설정', '/settings')),
      ],
    );
    // 관리자 계정이면 오른쪽에 "관리자 계정"을 보인다 (캔버스). 로그아웃은 [설정]에 있다 (D-291)
    final Widget? account = admin && !isNarrow(context)
        ? _glassed(WordText('관리자 계정', style: TextStyle(fontSize: 13, color: dark ? picSubColor : lightSubColor)))
        : null;
    if (MediaQuery.sizeOf(context).width < topBarWideWidth) {
      // 좁으면 메뉴(넘치면 줄여 보임)만 둔다. design 시안: 로고는 없앴다
      return Container(
        height: _narrowBarHeight,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          spacing: 8,
          children: [
            Expanded(
              child: FittedBox(fit: BoxFit.scaleDown, child: _glassed(nav)),
            ),
          ],
        ),
      );
    }
    return Container(
      height: _barHeight,
      padding: _barPadding,
      child: Row(
        children: [
          // design 시안: 왼쪽 로고는 없앴다. 메뉴가 가운데 오도록 오른쪽과 같은 폭만 비워 둔다
          const Spacer(),
          _glassed(nav),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              // 창이 빠듯하면 넘치지 않게 조금 줄여 보인다
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: account ?? const SizedBox.shrink(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 상단 메뉴 + 지금 메뉴 뒤의 반투명 타원 (design_car).
/// 화면마다 상단 바가 새로 만들어지므로, 직전 화면의 메뉴를 [_lastNav]에 기억해 두고
/// 새 화면이 뜨면 타원이 그 자리에서 지금 메뉴로 미끄러진다.
class _SlidingNav extends StatefulWidget {
  const _SlidingNav({required this.current, required this.items, required this.spacing, this.dark = false});

  final bool dark;

  final NavItem? current;
  final List<(NavItem, Widget)> items;
  final double spacing;

  static NavItem? _lastNav;

  @override
  State<_SlidingNav> createState() => _SlidingNavState();
}

class _SlidingNavState extends State<_SlidingNav> {
  final _stackKey = GlobalKey();
  final _keys = <NavItem, GlobalKey>{};
  Rect? _pill; // 타원 자리. null이면 그리지 않는다
  bool _animate = false; // 처음 자리를 잡을 때는 움직이지 않고, 그다음부터 미끄러진다

  GlobalKey _keyOf(NavItem item) => _keys.putIfAbsent(item, GlobalKey.new);

  Rect? _rectOf(NavItem? item) {
    final stack = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    final box = item == null ? null : _keys[item]?.currentContext?.findRenderObject() as RenderBox?;
    if (stack == null || box == null || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero, ancestor: stack) & box.size;
  }

  void _measure() {
    if (!mounted) return;
    final target = _rectOf(widget.current);
    if (_pill == null) {
      // 첫 그림: 직전 화면의 메뉴 자리에서 시작한다. 없으면 지금 자리에 바로 둔다
      final from = _rectOf(_SlidingNav._lastNav) ?? target;
      _SlidingNav._lastNav = widget.current;
      if (from == null) return;
      setState(() {
        _pill = from;
        _animate = false;
      });
      if (from != target) WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
      return;
    }
    if (target != _pill) {
      setState(() {
        _pill = target;
        _animate = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    final pill = _pill;
    return Stack(
      key: _stackKey,
      children: [
        if (pill != null)
          AnimatedPositioned(
            duration: _animate ? const Duration(milliseconds: 420) : Duration.zero,
            curve: Curves.easeOutCubic,
            left: pill.left,
            top: pill.top,
            width: pill.width,
            height: pill.height,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: pillColor.withValues(alpha: widget.dark ? 0.22 : 0.10),
                  border: Border.all(color: (widget.dark ? picAccentLightColor : pillColor).withValues(alpha: 0.3)),
                ),
              ),
            ),
          ),
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: widget.spacing,
          children: [for (final (item, child) in widget.items) KeyedSubtree(key: _keyOf(item), child: child)],
        ),
      ],
    );
  }
}

/// 구역 틀. 새 컨셉(D-305)의 위쪽 1px 선을 design_car 시안에서 어두운 유리 카드로 바꿨다.
/// [border]를 주면 그 테두리의 상자(모서리 16)로 그린다 (예: 고정한 후보).
class PageCard extends StatelessWidget {
  const PageCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(vertical: 24),
    this.border,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  /// 상자로 둘러야 할 때 쓸 테두리.
  final BoxBorder? border;

  // design_car: 어두운 유리 카드 (사건 목록과 같은 [DarkGlass]). 카드끼리는 16 띄운다
  @override
  Widget build(BuildContext context) {
    if (border != null) {
      return Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(cardRadius), border: border),
        // 안의 목록 줄·버튼 물결이 바탕에 가리지 않게 한다
        child: Material(type: MaterialType.transparency, child: child),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: DarkGlass(radius: 24, padding: padding.add(const EdgeInsets.symmetric(horizontal: 22)), child: child),
    );
  }
}

/// 가운데 큰 아이콘·제목·설명·버튼을 두는 상태 카드 (빈 목록, 완료, 보관 종료 등).
class StateCard extends StatelessWidget {
  const StateCard({
    super.key,
    this.icon,
    this.iconColor = pointColor,
    this.leading,
    this.title,
    this.messages = const [],
    this.actions = const [],
  });

  final IconData? icon;
  final Color iconColor;

  /// 아이콘 대신 둘 위젯 (예: 진행 표시).
  final Widget? leading;
  final String? title;
  final List<String> messages;
  final List<Widget> actions;

  // design_car: 어두운 유리 카드 가운데에 빛나는 아이콘([HaloIcon]) · 큰 문장 · 설명 · 버튼
  @override
  Widget build(BuildContext context) {
    final icon = this.icon;
    final leading = this.leading ?? (icon == null ? null : HaloIcon(icon: icon, color: iconColor));
    final title = this.title;
    return PageCard(
      padding: const EdgeInsets.symmetric(vertical: 52),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: Column(
            children: [
              if (leading != null) ...[leading, const SizedBox(height: 26)],
              if (title != null)
                WordText(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, height: 1.35),
                ),
              for (final (i, m) in messages.indexed) ...[
                SizedBox(height: i == 0 && title == null ? 0 : 12),
                WordText(
                  m,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: title == null && i == 0 ? 20 : 15,
                    fontWeight: title == null && i == 0 ? FontWeight.w600 : FontWeight.w400,
                    height: 1.65,
                    color: title == null && i == 0 ? inkColor : subColor,
                  ),
                ),
              ],
              if (actions.isNotEmpty) ...[
                const SizedBox(height: 28),
                Wrap(alignment: WrapAlignment.center, spacing: 12, runSpacing: 8, children: actions),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 상태 카드 가운데 빛나는 아이콘 (design_car). 옅은 [color] 빛 동그라미 안에 아이콘이 있고,
/// 바깥으로 고리가 천천히 퍼져 나간다. [spinning]이면 동그라미 둘레를 빛나는 호가 돈다(진행 중).
/// "동작 줄이기"가 켜져 있으면 움직이지 않는다.
class HaloIcon extends StatefulWidget {
  const HaloIcon({super.key, required this.icon, this.color = pointColor, this.spinning = false, this.filled = false});

  final IconData icon;
  final Color color;
  final bool spinning;

  /// 동그라미를 [color]로 꽉 채우고 아이콘을 흰색으로 (완료 등 끝난 상태).
  final bool filled;

  @override
  State<HaloIcon> createState() => _HaloIconState();
}

class _HaloIconState extends State<HaloIcon> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2600));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.color;
    const size = 140.0;
    const core = 92.0;
    return ExcludeSemantics(
      child: SizedBox(
        width: size,
        height: size,
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) {
            final t = _c.value;
            Widget ring(double phase) {
              final v = (t + phase) % 1.0;
              return Transform.scale(
                scale: 1 + 0.5 * v,
                child: Container(
                  width: core,
                  height: core,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: c.withValues(alpha: 0.4 * (1 - v)), width: 1.5),
                  ),
                ),
              );
            }

            return Stack(
              alignment: Alignment.center,
              children: [
                ring(0),
                ring(0.5),
                // 빛 번짐
                Container(
                  width: size,
                  height: size,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(colors: [c.withValues(alpha: 0.22), c.withValues(alpha: 0)]),
                  ),
                ),
                Container(
                  width: core,
                  height: core,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.filled ? pillColor : null,
                    gradient: widget.filled
                        ? null
                        : RadialGradient(colors: [c.withValues(alpha: 0.26), c.withValues(alpha: 0.06)]),
                    border: Border.all(color: widget.filled ? pillColor : c.withValues(alpha: 0.55), width: 1.5),
                    boxShadow: [
                      BoxShadow(color: (widget.filled ? pillColor : c).withValues(alpha: 0.35), blurRadius: 28),
                    ],
                  ),
                  child: Icon(widget.icon, size: 40, color: widget.filled ? whiteColor : c),
                ),
                if (widget.spinning)
                  Transform.rotate(
                    angle: t * 2 * 3.141592653589793,
                    child: CustomPaint(size: const Size(core + 16, core + 16), painter: _ArcPainter(c)),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// [HaloIcon]이 돌 때 둘레에 그리는 빛나는 호 (꼬리로 갈수록 흐려진다).
class _ArcPainter extends CustomPainter {
  _ArcPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(colors: [color.withValues(alpha: 0), color]).createShader(rect);
    canvas.drawArc(rect.deflate(1.5), 0, 3.141592653589793 * 1.6, false, paint);
  }

  @override
  bool shouldRepaint(_ArcPainter old) => old.color != color;
}

/// 상태 카드 안 큰 버튼 (높이 48).
final largeButtonStyle = FilledButton.styleFrom(
  minimumSize: const Size(0, 48),
  padding: const EdgeInsets.symmetric(horizontal: 28),
);

/// 분석·묶음 준비 중 진행 표시.
class BigSpinner extends StatelessWidget {
  const BigSpinner({super.key});

  // design_car: 빛나는 동그라미 둘레를 호가 도는 진행 표시
  @override
  Widget build(BuildContext context) => const HaloIcon(icon: Icons.auto_awesome_rounded, spinning: true);
}

/// 카드 안 소제목 (캔버스 h2 16px).
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) =>
      WordText(text, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600));
}

/// 안내 문구 블록.
class Notice extends StatelessWidget {
  const Notice(this.text, {super.key, this.icon = Icons.info_outline, this.color = subColor});

  final String text;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return PageCard(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 12),
          Expanded(child: WordText(text, style: const TextStyle(fontSize: 15, height: 1.5))),
        ],
      ),
    );
  }
}

/// "이름 | 값 | (버튼)" 한 줄. 아래 1px 연한 선(`hair`), 이름은 작은 소제목 글자, 값은 17px 600 (캔버스 새 컨셉, D-305).
class KeyValueRow extends StatelessWidget {
  const KeyValueRow({super.key, required this.label, required this.value});

  final String label;
  final Widget value;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 14),
    decoration: const BoxDecoration(
      border: Border(bottom: BorderSide(color: lineColor)),
    ),
    child: Row(
      children: [
        SizedBox(
          width: isNarrow(context) ? 112 : 200,
          child: WordText(label, style: kickerStyle),
        ),
        Expanded(
          child: DefaultTextStyle.merge(
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            child: value,
          ),
        ),
      ],
    ),
  );
}

/// "이름 ··· ›" 한 줄. 아래 연한 선이 있고 줄 전체를 눌러 고른다 (캔버스 새 컨셉, D-305).
class OptionRow extends StatelessWidget {
  const OptionRow({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Container(
      constraints: const BoxConstraints(minHeight: 60),
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: lineColor)),
      ),
      child: Row(
        children: [
          Expanded(
            child: WordText(label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ),
          const WordText('›', style: TextStyle(fontSize: 20, color: progressColor)),
        ],
      ),
    ),
  );
}

/// 연필 아이콘 버튼 (캔버스: 이름 옆 16px 회색 연필). 이름 수정·아이디 변경에 쓴다.
class EditIconButton extends StatelessWidget {
  const EditIconButton({super.key, required this.tooltip, required this.onPressed, this.color});

  final String tooltip;
  final VoidCallback onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    iconSize: 16,
    visualDensity: VisualDensity.compact,
    color: color ?? doneChipColor,
    icon: const Icon(Icons.edit_outlined),
  );
}

/// 휴지통 아이콘 버튼 (캔버스: 줄 끝 20px 빨간 휴지통).
class DeleteIconButton extends StatelessWidget {
  const DeleteIconButton({super.key, required this.tooltip, required this.onPressed, this.color});

  final String tooltip;
  final VoidCallback onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    iconSize: 20,
    color: color ?? failChipColor,
    icon: const Icon(Icons.delete_outline),
  );
}

/// 작게 보이는 보조 문구 (열람기한 등).
class SmallText extends StatelessWidget {
  const SmallText(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) =>
      WordText(text, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color));
}

/// 상태 점 + 글자의 모양 (07장 2.2, D-305). 점과 글자는 같은 색이다 (design_car). [dot]이 null이면 글자색 테두리의 빈 점이다.
typedef StatusDotStyle = ({Color? dot, Color text});

/// 상태 글자(07장 2.2)에서 점 모양을 고른다. 모르는 글자는 회색 점이다.
StatusDotStyle statusDotStyle(String label) => switch (label) {
  '확인 완료' => (dot: pointColor, text: pointColor),
  // 내가 할 일: 관리자의 업로드 필요·검수 필요·후보 선택 가능, 피해자의 사전 입력 필요. 점과 글자 모두 진한 분홍
  '후보 선택 가능' || '업로드 필요' || '검수 필요' || '사전 입력 필요' => (dot: actionStatusColor, text: actionStatusColor),
  '분석 완료' => (dot: inkColor, text: inkColor), // 피해자 계정의 분석 완료
  '분석 실패' || '업로드 확인 안 됨' => (dot: failChipColor, text: failChipColor),
  '수락 대기 중' || '종료됨' => (dot: null, text: subColor),
  _ => (dot: waitingStatusColor, text: waitingStatusColor), // 업로드 중·대기 중·입력 대기 중·분석 중, 그 밖
};

/// 상태를 점(7px) + 글자로 보인다. 칩 대신 쓴다 (D-305).
class StatusDot extends StatelessWidget {
  const StatusDot(this.label, {super.key, this.strike = false});

  final String label;

  /// 보관 기간이 끝난 줄처럼 글자에 가운데 줄을 긋는다.
  final bool strike;

  @override
  Widget build(BuildContext context) {
    final style = statusDotStyle(label);
    final dot = style.dot;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: dot,
            border: dot == null ? Border.all(color: style.text, width: 1.5) : null,
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: WordText(
            label,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: style.text,
              decoration: strike ? TextDecoration.lineThrough : null,
            ),
          ),
        ),
      ],
    );
  }
}

/// 선으로만 나눈 표 (D-305). 머리 줄 아래 1px 검은 선, 줄마다 [LineRow]가 연한 선을 긋는다.
class LineTable extends StatelessWidget {
  const LineTable({super.key, this.header, required this.rows});

  /// 머리 줄 (칸 이름). 없으면 선 없이 줄만 둔다.
  final Widget? header;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (header != null)
        Container(
          padding: const EdgeInsets.only(bottom: 12),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: accentLineColor)),
          ),
          child: header,
        ),
      ...rows,
    ],
  );
}

/// [LineTable]의 한 줄: 높이 64, 아래 1px #E2E8F0 선, 마우스를 올리면 옅은 파란 그라데이션.
/// [onTap]이 있으면 줄 전체를 눌러 연다.
class LineRow extends StatefulWidget {
  const LineRow({super.key, required this.child, this.onTap, this.dark = false});

  final Widget child;
  final VoidCallback? onTap;

  /// 어두운 유리 안: 구분선을 옅은 흰 선으로 긋는다.
  final bool dark;

  @override
  State<LineRow> createState() => _LineRowState();
}

class _LineRowState extends State<LineRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hover = true),
    onExit: (_) => setState(() => _hover = false),
    cursor: widget.onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
    child: InkWell(
      onTap: widget.onTap,
      hoverColor: Colors.transparent,
      child: Container(
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: widget.dark ? const Color(0x14FFFFFF) : lineColor)),
          gradient: _hover ? const LinearGradient(colors: [Color(0x1AC92A85), Color(0x00C92A85)]) : null,
        ),
        child: widget.child,
      ),
    ),
  );
}

/// 진행도·입력 단계: 굵기 4 막대 + 번호·이름 (D-305). [current]는 0부터이고, 그 단계까지 막대가 켜진다.
class StepBar extends StatelessWidget {
  const StepBar({super.key, required this.steps, required this.current});

  final List<String> steps;
  final int current;

  // design_car: 동그라미를 선으로 잇는 가로 단계 표시. 끝난 단계는 분홍 체크, 지금 단계는 빛나는 분홍 고리,
  // 남은 단계는 흐린 번호. 지나온 선은 분홍
  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (var i = 0; i < steps.length; i++)
        Expanded(
          child: Semantics(
            selected: i == current,
            child: Column(
              children: [
                SizedBox(
                  height: 34,
                  child: Row(
                    children: [
                      Expanded(child: _line(i > 0, i <= current)),
                      _circle(i),
                      Expanded(child: _line(i < steps.length - 1, i < current)),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                WordText(
                  '${(i + 1).toString().padLeft(2, '0')} ${steps[i]}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: i == current ? FontWeight.w700 : FontWeight.w400,
                    color: i == current ? pointColor : (i < current ? subColor : noteColor),
                  ),
                ),
              ],
            ),
          ),
        ),
    ],
  );

  Widget _line(bool visible, bool done) => visible
      ? Container(height: 2, color: done ? focusLineColor.withValues(alpha: 0.8) : lineColor)
      : const SizedBox.shrink();

  Widget _circle(int i) {
    final done = i < current;
    final now = i == current;
    return Container(
      width: now ? 34 : 28,
      height: now ? 34 : 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: done ? pillColor : (now ? pillColor.withValues(alpha: 0.2) : const Color(0xFF1D1A26)),
        border: Border.all(color: done || now ? pillColor : hairColor, width: now ? 2 : 1.5),
        boxShadow: now ? [BoxShadow(color: pillColor.withValues(alpha: 0.5), blurRadius: 16)] : null,
      ),
      child: done
          ? const Icon(Icons.check_rounded, size: 16, color: whiteColor)
          : WordText(
              '${i + 1}',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: now ? inkColor : noteColor),
            ),
    );
  }
}

/// 연결·업로드 화면 오른쪽의 01·02·03 안내 (D-305). 줄마다 위쪽 1px 연한 선으로 나눈다.
class SideSteps extends StatelessWidget {
  const SideSteps({super.key, required this.items});

  final List<({String title, String text})> items;

  @override
  Widget build(BuildContext context) => Container(
    decoration: const BoxDecoration(
      border: Border(top: BorderSide(color: accentLineColor)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < items.length; i++)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 18),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: lineColor)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 44,
                  child: WordText(
                    (i + 1).toString().padLeft(2, '0'),
                    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w300, color: pillColor, height: 1),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      WordText(items[i].title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      WordText(items[i].text, style: const TextStyle(fontSize: 14, height: 1.5, color: subColor)),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
  );
}

/// 왼쪽 내용 + 오른쪽 안내(폭 380)를 나란히 둔다. 좁은 창에서는 안내를 아래로 보낸다 (연결·업로드 화면).
class SideLayout extends StatelessWidget {
  const SideLayout({super.key, required this.main, required this.side});

  final Widget main;
  final Widget side;

  @override
  Widget build(BuildContext context) => isNarrow(context)
      ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [main, const SizedBox(height: 32), side])
      : Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: main),
            const SizedBox(width: 72),
            SizedBox(width: 380, child: side),
          ],
        );
}

/// 밑줄 입력칸 위에 작은 칸 이름을 둔다 (캔버스 `.field`). 밑줄·포커스 색은 테마가 정한다.
class UnderlineField extends StatelessWidget {
  const UnderlineField({super.key, required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WordText(label, style: kickerStyle),
        const SizedBox(height: 2),
        child,
      ],
    ),
  );
}
