import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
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
      title: Text('[$action] 버튼을 눌렀습니다'),
      content: const Text('백엔드 연결 필요 — 지금은 서버에 보내지 않고 예시 데이터로 다음 화면을 보여줍니다.'),
      actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('확인'))],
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
    ..showSnackBar(SnackBar(content: Text(message)));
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
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: title == null ? null : Text(title),
      content: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 392), child: content ?? Text(message)),
      actions: [
        OutlinedButton(onPressed: () => Navigator.pop(context, false), child: Text(cancelLabel)),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(okLabel)),
      ],
    ),
  );
  return ok ?? false;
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

  @override
  Widget build(BuildContext context) {
    final side = isNarrow(context) ? 16.0 : 40.0;
    final Widget body;
    if (!scrollBody) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _TopBar(current: current, canLeave: canLeave),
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
                      if (title != null || eyebrow != null) ...[_heading(), const SizedBox(height: 16)],
                      Expanded(child: child),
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
          if (!stage) _TopBar(current: current, canLeave: canLeave),
          Expanded(
            child: SingleChildScrollView(
              // stage 화면은 마우스 휠 한 칸을 순간이동 대신 짧게 미끄러지듯 움직인다
              controller: stage ? SmoothWheelController.of(context) : null,
              padding: stage ? EdgeInsets.zero : EdgeInsets.fromLTRB(side, _bodyTop, side, 40),
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: stage ? double.infinity : maxWidth),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (title != null || eyebrow != null) ...[_heading(), const SizedBox(height: 16)],
                      child,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }
    // 흰 바탕 + 파란 빛 번짐 두 개가 맨 뒤에 깔린다 (D-305)
    return Scaffold(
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
  }

  Widget _heading() =>
      PageHeading(title: title, kicker: eyebrow, notes: eyebrowNotes, strong: titleStrong, actions: actions);
}

/// 화면 바탕 (캔버스 새 컨셉 D-305의 빛 번짐을 design_car 시안에서 파스텔 바탕으로 바꿈).
class PageGlow extends StatelessWidget {
  const PageGlow({super.key});

  // design_car: 이용 안내 주차장 장면과 같은 살구·라벤더 파스텔을 화면 전체에 깐다 (움직이지 않는다)
  @override
  Widget build(BuildContext context) => const IgnorePointer(
    child: ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(-0.6, -0.8),
            radius: 1.4,
            colors: [glowColorTop, glowColorMid, glowColorBottom],
            stops: [0, 0.5, 1],
          ),
        ),
      ),
    ),
  );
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

  @override
  Widget build(BuildContext context) {
    final title = this.title;
    final kicker = this.kicker;
    final size = isNarrow(context) ? 34.0 : (titleSize ?? 56.0);
    TextStyle style(FontWeight w) =>
        TextStyle(fontSize: size, fontWeight: w, color: inkColor, height: 1.15, letterSpacing: 0);
    Widget titleText(String title) {
      final strong = this.strong;
      final at = strong == null ? -1 : title.indexOf(strong);
      if (strong == null || at < 0) return Text(title, style: style(FontWeight.w600));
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
                    Text(kicker, style: kickerStyle),
                    for (final note in notes) ...[
                      const Text('|', style: TextStyle(fontSize: 13, color: noteColor)),
                      Text(note, style: const TextStyle(fontSize: 13, color: noteColor)),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
              ],
              if (title != null) titleText(title),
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
  const _TopBar({this.current, this.canLeave, this.glass = true}); // design_car: 모든 화면에서 유리 메뉴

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
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          padding: round ? const EdgeInsets.all(6) : const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: radius,
            color: Colors.white.withValues(alpha: 0.72),
            border: Border.all(color: Colors.white.withValues(alpha: 0.9)),
          ),
          child: child,
        ),
      ),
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
            foregroundColor: selected ? pointColor : subColor,
            // 지금 화면만 굵게 (캔버스 700 → 가까운 800, D-305)
            textStyle: TextStyle(
              fontFamily: appFontFamily,
              fontSize: 16,
              fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
            ),
          ),
          child: Badge.count(count: badge, isLabelVisible: badge > 0, offset: const Offset(12, -6), child: Text(label)),
        ),
      );
    }

    final narrow = isNarrow(context);
    final nav = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: narrow ? 4 : 32,
      children: [
        // 메뉴 이름은 와이어프레임 캔버스를 따른다 (D-237)
        if (me != null) menu(NavItem.info, 'Info.', '/info'),
        menu(NavItem.videos, '사건 목록', '/videos'),
        if (admin) menu(NavItem.link, '사건 관계자 연결', '/cases/new'),
        if (me != null) menu(NavItem.notifications, '채팅', '/notifications', badge: badgeCount),
        if (me != null) menu(NavItem.settings, '설정', '/settings'),
      ],
    );
    // 관리자 계정이면 오른쪽에 "관리자 계정"을 보인다 (캔버스). 로그아웃은 [설정]에 있다 (D-291)
    final Widget? account = admin && !isNarrow(context)
        ? _glassed(const Text('관리자 계정', style: TextStyle(fontSize: 13, color: subColor)))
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

/// 구역 틀. 새 컨셉(D-305)의 위쪽 1px 선을 design_car 시안에서 반투명 흰 유리 카드로 바꿨다.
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

  // design_car: 위쪽 선 대신 반투명 흰 유리 카드 (이용 안내 카드와 같은 느낌). 카드끼리는 16 띄운다
  @override
  Widget build(BuildContext context) => Container(
    margin: border == null ? const EdgeInsets.only(bottom: 16) : null,
    padding: border == null ? padding.add(const EdgeInsets.symmetric(horizontal: 22)) : const EdgeInsets.all(20),
    decoration: border == null
        ? BoxDecoration(
            color: Colors.white.withValues(alpha: 0.62),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: Colors.white.withValues(alpha: 0.9)),
            boxShadow: [BoxShadow(color: inkColor.withValues(alpha: 0.05), blurRadius: 24, offset: const Offset(0, 8))],
          )
        : BoxDecoration(borderRadius: BorderRadius.circular(cardRadius), border: border),
    // 안의 목록 줄·버튼 물결이 바탕에 가리지 않게 한다
    child: Material(type: MaterialType.transparency, child: child),
  );
}

/// 가운데 큰 아이콘·제목·설명·버튼을 두는 상태 카드 (빈 목록, 완료, 보관 종료 등).
class StateCard extends StatelessWidget {
  const StateCard({
    super.key,
    this.icon,
    this.iconColor = progressColor,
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

  @override
  Widget build(BuildContext context) {
    final icon = this.icon;
    final leading = this.leading ?? (icon == null ? null : Icon(icon, size: 36, color: iconColor));
    final title = this.title;
    // 캔버스 새 컨셉: 검은 윗선 아래 왼쪽 정렬 큰 문장 + 설명 + 알약 버튼 (D-305)
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.only(top: 28, bottom: 40),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: accentLineColor)),
      ),
      child: Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (leading != null) ...[leading, const SizedBox(height: 16)],
              if (title != null)
                Text(title, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w600, height: 1.35)),
              for (final m in messages) ...[
                const SizedBox(height: 14),
                Text(m, style: const TextStyle(fontSize: 16, height: 1.8, color: subColor)),
              ],
              if (actions.isNotEmpty) ...[
                const SizedBox(height: 24),
                Wrap(spacing: 12, runSpacing: 8, children: actions),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 상태 카드 안 큰 버튼 (높이 48).
final largeButtonStyle = FilledButton.styleFrom(
  minimumSize: const Size(0, 48),
  padding: const EdgeInsets.symmetric(horizontal: 28),
);

/// 분석·묶음 준비 중 진행 표시 (지름 80, 두께 7).
class BigSpinner extends StatelessWidget {
  const BigSpinner({super.key});

  @override
  Widget build(BuildContext context) =>
      const SizedBox(width: 80, height: 80, child: CircularProgressIndicator(strokeWidth: 7));
}

/// 카드 안 소제목 (캔버스 h2 16px).
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Text(text, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600));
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
          Expanded(child: Text(text, style: const TextStyle(fontSize: 15, height: 1.5))),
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
          child: Text(label, style: kickerStyle),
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
            child: Text(label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ),
          const Text('›', style: TextStyle(fontSize: 20, color: progressColor)),
        ],
      ),
    ),
  );
}

/// 연필 아이콘 버튼 (캔버스: 이름 옆 16px 회색 연필). 이름 수정·아이디 변경에 쓴다.
class EditIconButton extends StatelessWidget {
  const EditIconButton({super.key, required this.tooltip, required this.onPressed});

  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    iconSize: 16,
    visualDensity: VisualDensity.compact,
    color: doneChipColor,
    icon: const Icon(Icons.edit_outlined),
  );
}

/// 휴지통 아이콘 버튼 (캔버스: 줄 끝 20px 빨간 휴지통).
class DeleteIconButton extends StatelessWidget {
  const DeleteIconButton({super.key, required this.tooltip, required this.onPressed});

  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    iconSize: 20,
    color: failChipColor,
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
      Text(text, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color));
}

/// 상태 점 + 글자의 모양 (07장 2.2, D-305). 점과 글자는 같은 색이다 (design_car). [dot]이 null이면 글자색 테두리의 빈 점이다.
typedef StatusDotStyle = ({Color? dot, Color text});

/// 상태 글자(07장 2.2)에서 점 모양을 고른다. 모르는 글자는 회색 점이다.
StatusDotStyle statusDotStyle(String label) => switch (label) {
  '확인 완료' => (dot: pointColor, text: pointColor),
  // 내가 할 일: 관리자의 업로드 필요·후보 선택 가능, 피해자의 사전 입력 필요. 점과 글자 모두 진한 분홍
  '후보 선택 가능' || '업로드 필요' || '사전 입력 필요' => (dot: actionStatusColor, text: actionStatusColor),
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
          child: Text(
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
  const LineRow({super.key, required this.child, this.onTap});

  final Widget child;
  final VoidCallback? onTap;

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
          border: const Border(bottom: BorderSide(color: lineColor)),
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

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 8,
    children: [
      for (var i = 0; i < steps.length; i++)
        Expanded(
          child: Semantics(
            selected: i == current,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  height: 4,
                  decoration: BoxDecoration(
                    color: i <= current ? focusLineColor : lineColor,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '${(i + 1).toString().padLeft(2, '0')} ${steps[i]}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: i == current ? FontWeight.w600 : FontWeight.w400,
                    // 파랑 글자는 4.5:1이 되는 진한 파랑 (D-305 주의점)
                    color: i == current ? pillColor : subColor,
                  ),
                ),
              ],
            ),
          ),
        ),
    ],
  );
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
                  child: Text(
                    (i + 1).toString().padLeft(2, '0'),
                    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w300, color: pillColor, height: 1),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(items[i].title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Text(items[i].text, style: const TextStyle(fontSize: 14, height: 1.5, color: subColor)),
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
        Text(label, style: kickerStyle),
        const SizedBox(height: 2),
        child,
      ],
    ),
  );
}

/// design 시안 화면의 휠 스크롤. 장면(StickyScene)이 화면에 붙어 있는 구간에서는 한 번 쓸어 넘기면(휠 한 번·터치패드 한 번)
/// 다음 멈춤 지점([ScrollStops])까지 한 장면 넘어가고, 그 동작에 딸려 오는 관성 입력은 흘려보낸다.
/// 장면 구간 밖(아래쪽 일반 구역)에서는 휠 한 칸씩 짧게 미끄러지듯 움직인다. 끌기·터치·키보드 스크롤은 그대로다.
/// "동작 줄이기"가 켜져 있으면 원래대로 바로 움직인다.
class SmoothWheelController extends ScrollController {
  static final _byContext = Expando<SmoothWheelController>();

  /// 화면(Element)마다 하나씩 만들어 다시 그려도 같은 컨트롤러를 쓴다.
  static SmoothWheelController of(BuildContext context) => _byContext[context] ??= SmoothWheelController();

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) =>
      _SmoothWheelPosition(
        physics: physics,
        context: context,
        oldPosition: oldPosition,
        initialPixels: initialScrollOffset,
        keepScrollOffset: keepScrollOffset,
        debugLabel: debugLabel,
      );
}

class _SmoothWheelPosition extends ScrollPositionWithSingleContext {
  _SmoothWheelPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
    super.initialPixels,
    super.keepScrollOffset,
    super.debugLabel,
  });

  /// 한 칸 미끄러지는 시간 (멈춤 지점이 멀면 조금 더 길어진다).
  static const glide = Duration(milliseconds: 700);

  /// 휠 입력 사이가 이보다 짧으면 같은 동작에 딸려 온 입력(관성)으로 본다.
  static const sameGesture = Duration(milliseconds: 220);

  DateTime _movingUntil = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastWheel = DateTime.fromMillisecondsSinceEpoch(0);
  double _lastAbs = 0;
  double _lastDir = 0;

  @override
  void pointerScroll(double delta) {
    final reduce = MediaQuery.maybeDisableAnimationsOf(context.notificationContext!) ?? false;
    if (reduce) return super.pointerScroll(delta);
    // 아주 작은 움직임(터치패드 떨림)은 흘려보낸다
    final now = DateTime.now();
    if (delta.abs() < 4) return;
    // 장면(StickyScene) 구간 밖(아래쪽 일반 구역)은 휠 한 칸씩 부드럽게 움직인다
    if (!ScrollStops.inZone(pixels, viewportDimension)) return _glideBy(delta);
    // 한 번 쓸어 넘기면 한 장면: 새 동작인지 가린다.
    // 잠깐 멈췄다 다시 굴렸거나, 방향이 바뀌었거나, 약해지던 관성 중에 다시 세게 쓸었으면 새 동작이다.
    final abs = delta.abs();
    final dir = delta.sign;
    final newGesture =
        now.difference(_lastWheel) > sameGesture || dir != _lastDir || (abs >= 30 && abs > _lastAbs * 1.5);
    _lastWheel = now;
    _lastAbs = abs;
    _lastDir = dir;
    // 미끄러지는 중이거나, 방금 동작에 딸려 온 관성이면 흘려보낸다
    if (now.isBefore(_movingUntil) || !newGesture) return;
    final next = _nextStop(delta.sign);
    // 이 방향으로 더 멈출 장면이 없으면 (예: 마지막 장면 다음) 일반 구역처럼 한 칸씩
    if (next == null) return _glideBy(delta);
    final to = next.clamp(minScrollExtent, maxScrollExtent);
    if ((to - pixels).abs() < 1) return;
    _freeTarget = null;
    // 먼 멈춤 지점일수록 조금 더 길게 미끄러진다
    final ratio = ((to - pixels).abs() / viewportDimension).clamp(0.5, 2.0);
    final duration = Duration(milliseconds: (glide.inMilliseconds * (0.6 + 0.35 * ratio)).round());
    _movingUntil = now.add(duration);
    animateTo(to, duration: duration, curve: Curves.easeInOutCubic);
  }

  /// 휠 방향([dir] +1 아래, -1 위)으로 다음 멈춤 지점. 장면이 알려 준 멈춤 지점([ScrollStops])이
  /// 화면 높이의 [_reach]배 안에 있으면 거기, 없으면 null (일반 구역처럼 움직인다).
  double? _nextStop(double dir) {
    final limit = viewportDimension * _reach;
    final ahead = [
      for (final stop in ScrollStops.all)
        if ((stop - pixels) * dir > 2 && (stop - pixels).abs() <= limit) stop,
    ]..sort((a, b) => ((a - pixels).abs()).compareTo((b - pixels).abs()));
    return ahead.isNotEmpty ? ahead.first : null;
  }

  static const _reach = 2.0;

  /// 일반 구역: 휠 한 칸(약 100px)을 짧게 미끄러지듯. 빠르게 여러 번 굴리면 목표가 쌓여 이어서 미끄러진다.
  double? _freeTarget;

  void _glideBy(double delta) {
    final from = (_freeTarget != null && isScrollingNotifier.value) ? _freeTarget! : pixels;
    final to = (from + delta).clamp(minScrollExtent, maxScrollExtent);
    if ((to - pixels).abs() < 1) return;
    _freeTarget = to;
    animateTo(to, duration: const Duration(milliseconds: 380), curve: Curves.easeOutCubic);
  }
}

/// 스크롤이 멈춰야 하는 위치(스크롤 값) 목록. 장면(예: 이용 안내의 StickyScene)이 "여기서 멈춰라"를 알려 두면
/// [SmoothWheelController]가 휠 한 번에 다음 멈춤 지점까지 이동한다.
abstract final class ScrollStops {
  static final _byOwner = <Object, List<double>>{};

  static Iterable<double> get all => _byOwner.values.expand((e) => e);

  static void set(Object owner, List<double> offsets) => _byOwner[owner] = offsets;

  /// 장면이 화면에 붙어 있는 스크롤 구간. 이 구간(과 가까이 붙은 두 장면 사이)에서만 멈춤 지점으로 이동한다.
  static final _ranges = <Object, (double, double)>{};

  static void setRange(Object owner, double start, double end) => _ranges[owner] = (start, end);

  static bool inZone(double pixels, double viewport) {
    final ranges = _ranges.values.toList()..sort((a, b) => a.$1.compareTo(b.$1));
    for (var i = 0; i < ranges.length; i++) {
      final (start, end) = ranges[i];
      if (pixels >= start - 1 && pixels <= end + 1) return true;
      // 바로 이어지는 다음 장면과의 사이 (화면 높이 1.5배 안)
      if (i + 1 < ranges.length) {
        final nextStart = ranges[i + 1].$1;
        if (pixels > end && pixels < nextStart && nextStart - end < viewport * 1.5) return true;
      }
    }
    return false;
  }

  static void remove(Object owner) {
    _byOwner.remove(owner);
    _ranges.remove(owner);
  }
}
