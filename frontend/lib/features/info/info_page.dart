import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/session.dart';
import '../../core/widgets/common.dart';
import '../../core/models/account.dart';
import '../auth/signup_rules.dart';
import 'info_motion.dart';

typedef _Tip = ({String title, String text});

/// 경찰에 낼 자료: 확인이 끝나면 결과 화면에 남는 것 (PRD 3.5, D-85, D-210, 07장 2.9).
List<_Tip> _evidence({required bool admin}) => [
  (title: '영상 시작부터', text: '업로드한 원본 영상에서 사건 장면이 몇 시간 몇 분 몇 초에 있는지 알려 드립니다.'),
  (title: '추정 실제 시각', text: '관리자가 녹화 시작 시각을 입력했다면 실제 날짜와 시각도 함께 보여 드립니다.'),
  admin
      ? (title: '경찰에 전달', text: '원본 영상 기준 시간을 경찰에 그대로 전달하면, 경찰은 그 시각의 원본만 확인하면 됩니다.')
      : (title: '경찰에 전달', text: '피해자 계정에서도 고정한 장면의 시간을 다시 볼 수 있어, 신고할 때 그대로 전달하면 됩니다.'),
];

typedef _Guard = ({IconData icon, String title, String text});

/// 법적 안전장치: 영상을 합법적으로 직접 확인하게 하는 장치 (PRD 핵심 목표 1, D-40, D-211, D-213).
List<_Guard> _safeguards({required bool admin}) => [
  (icon: Icons.blur_on_rounded, title: '비식별화', text: '얼굴·번호판 등 다른 사람의 개인정보는 가린 영상으로만 확인합니다.'),
  admin
      ? (icon: Icons.verified_user_rounded, title: '관리·감독 아래 열람', text: '후보 화면에 들어갈 때마다 관리·감독 안내에 동의한 뒤 열람합니다.')
      : (icon: Icons.verified_user_rounded, title: '관리·감독 아래 열람', text: '후보 영상은 관리자 화면에서 관리자와 함께 봅니다.'),
  (icon: Icons.file_download_off_rounded, title: '다운로드 없음', text: '영상은 내려받을 수 없고, 고정한 장면의 시간만 남습니다.'),
  admin
      ? (icon: Icons.event_busy_rounded, title: '열람 기한', text: '기한이 지나면 영상과 후보를 다시 볼 수 없습니다.')
      : (icon: Icons.event_busy_rounded, title: '열람 기한', text: '기한이 지나면 영상과 시간을 다시 볼 수 없습니다.'),
];

/// 2.13 이용 안내 (두 계정). 로그인 뒤 첫 화면이며 계정에 맞는 안내만 보인다 (D-235).
/// 스크롤하거나 아래 [이전]·[다음] 버튼을 누르면 이야기가 넘어간다 (레퍼런스 design_reference/venom.mp4).
/// 1) 밝은 첫 화면: 큰 제목과 떠 있는 입력값 타일 5개 → 가운데 [CCTV 영상]만 남아 기능 꼬리표가 붙고, 기울며 떨어진다.
/// 2) 어두운 정지 장면: 화면에 붙은 채 내 차량 · 파손 부위 · 바닥 모서리 · 파손 상황(CCTV 쪽/건너편) 표시가 꼬리표와 함께 켜진다.
/// 3) 안내 · [사건 목록으로]. 3번(`meProvider`)만 부르고 새 API는 없다.
class InfoPage extends ConsumerStatefulWidget {
  const InfoPage({super.key, this.welcome = false});

  /// 가입을 마치고 처음 들어왔으면 환영 창을 한 번 띄운다 (D-371).
  final bool welcome;

  @override
  ConsumerState<InfoPage> createState() => _InfoPageState();
}

class _InfoPageState extends ConsumerState<InfoPage> {
  bool _welcomed = false;

  /// 환영 창. 닫으면 주소에서 `?welcome=1`을 빼 새로고침해도 다시 뜨지 않게 한다.
  Future<void> _showWelcome(Me me) async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text(welcomeTitle),
        content: Text(welcomeBody(me.name, admin: me.isAdmin)),
        actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('시작하기'))],
      ),
    );
    if (mounted) redirectTo(context, '/info');
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.watch(meProvider);
    final m = me.value;
    if (widget.welcome && !_welcomed && m != null) {
      _welcomed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showWelcome(m);
      });
    }
    ref.listen(meProvider, (_, next) {
      if (next.hasError) handleCommonError(context, next.error!);
    });
    return PageFrame(
      current: NavItem.info,
      stage: true,
      child: me.when(
        loading: () => const Padding(
          padding: EdgeInsets.all(120),
          child: Center(child: CircularProgressIndicator(color: venomAccentLightColor)),
        ),
        error: (_, _) => const SizedBox.shrink(),
        data: (m) => _InfoBody(admin: m.isAdmin),
      ),
    );
  }
}

/// 버튼으로 멈추는 지점. [at]은 창 높이의 몇 배만큼 내려간 곳인지, [ms]는 바로 앞 지점에서 내려오는 시간이다.
typedef _Stop = ({String name, double at, int ms});

class _InfoBody extends StatefulWidget {
  const _InfoBody({required this.admin});

  final bool admin;

  @override
  State<_InfoBody> createState() => _InfoBodyState();
}

/// 장면을 세로로 이어 두고 스크롤과 버튼 둘 다로 넘긴다. 스크롤은 굴린 만큼만 움직이고,
/// [이전]·[다음] 버튼(또는 ↑↓ 키)은 지금 위치에서 가까운 멈춤 지점까지 저절로 움직이며 그 사이 애니메이션을 재생한다.
/// 저절로 움직이는 중에 휠을 굴리면 그 자리에서 멈추고 스크롤을 따른다.
class _InfoBodyState extends State<_InfoBody> {
  static const _inputsEnd = _InputsScene.length - 1; // 주차장 장면은 끝나면 바로 정지 장면이 덮는다 (handOff)
  static const _stillEnd = _inputsEnd + _StillScene.length;

  /// 붙어 있는 정지 장면의 진행도 [p]가 되는 위치.
  static double _stillAt(double p) => _inputsEnd + p * (_StillScene.length - 1);

  // getter로 두어 핫 리로드에도 바뀐 멈춤 지점이 바로 반영된다 (static final은 처음 값이 남는다)
  static List<_Stop> get _stops => [
    (name: '처음', at: 0, ms: 0),
    // 주차하고 사건 넷의 꼬리표가 다 붙을 때까지 한 번에 (주차 약 3.6초 + 사건 약 7초)
    (name: '주차장', at: _InputsScene.eventsEnd, ms: 11100),
    (name: '표시하는 값', at: _stillAt(0.9), ms: 6000), // 제목·장면이 뜨고 표시 넷이 다 켜진 뒤
    (name: '경찰에 낼 자료', at: _stillEnd, ms: 1200),
    (name: '법적 안전장치', at: _stillEnd + 1, ms: 1000),
  ];

  late final _scroll = ScrollController()..addListener(_sync);
  int _index = 0; // 이미 지난(또는 버튼으로 가고 있는) 멈춤 지점
  bool _atTop = true;
  int? _target; // 버튼으로 움직이는 동안의 목적지
  int _run = 0; // 버튼을 잇달아 눌렀을 때 앞 움직임의 끝남 신호를 무시하기 위한 번호
  double? _viewHeight;

  /// 지금 위치 (창 높이의 몇 배만큼 내려왔는지).
  double get _at => _scroll.hasClients ? _scroll.position.pixels / _viewHeight! : 0;

  static const _near = 0.005; // 이만큼 안쪽이면 멈춤 지점에 있는 것으로 본다

  bool _precached = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_precached) {
      // 차 그림은 주차장이 뜨기 전에 미리 불러 둔다 (늦으면 양옆 차가 잠깐 안 보인다)
      _precached = true;
      TurntableCar.precacheAll(context);
    }
    final height = MediaQuery.sizeOf(context).height;
    if (_viewHeight != null && _viewHeight != height) {
      // 창 높이가 바뀌어도 보던 장면에 머문다
      final at = _target == null ? _at : _stops[_target!].at;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _scroll.jumpTo(at * height);
      });
    }
    _viewHeight = height;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 스크롤 위치에 맞춰 버튼을 고친다. 버튼으로 움직이는 동안은 목적지를 기준으로 둔다.
  void _sync() {
    if (!mounted) return;
    final index = _target ?? math.max(0, _stops.lastIndexWhere((s) => s.at <= _at + _near));
    final atTop = _target == null ? _at <= _near : _target == 0;
    if (index != _index || atTop != _atTop) {
      setState(() {
        _index = index;
        _atTop = atTop;
      });
    }
  }

  void _next() => _goTo(_index + 1);

  /// 두 지점 사이에 있으면 먼저 바로 위 지점으로, 지점 위에 있으면 그 앞 지점으로 간다.
  void _previous() => _goTo(_target == null && _at > _stops[_index].at + _near ? _index : _index - 1);

  /// [from]에서 [to]까지 내려가는 시간. 지점 사이 일부만 움직이면 그만큼만 센다.
  double _msBetween(double from, double to) {
    var ms = 0.0;
    for (var i = 1; i < _stops.length; i++) {
      final a = _stops[i - 1].at;
      final b = _stops[i].at;
      ms += _stops[i].ms * math.max(0, math.min(to, b) - math.max(from, a)) / (b - a);
    }
    return ms;
  }

  Future<void> _goTo(int target) async {
    if (target < 0 || target >= _stops.length) return;
    final at = _stops[target].at;
    final pixels = at * _viewHeight!;
    if (reduceMotion(context)) {
      _scroll.jumpTo(pixels);
      return;
    }
    // 올라갈 때는 이미 본 장면이라 조금 빠르게, [처음으로]는 길어도 2.4초
    final down = at > _at;
    final ms = down ? _msBetween(_at, at) : math.min(_msBetween(at, _at) * 0.6, 2400);
    final run = ++_run;
    _target = target;
    _sync();
    await _scroll.animateTo(
      pixels,
      duration: Duration(milliseconds: math.max(300, ms.round())),
      curve: Curves.easeInOut,
    );
    // 다 왔거나 휠로 끊겼다: 다시 스크롤 위치를 따른다
    if (!mounted || run != _run) return;
    _target = null;
    _sync();
  }

  @override
  Widget build(BuildContext context) {
    final admin = widget.admin;
    final last = _index == _stops.length - 1;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): _next,
        const SingleActivator(LogicalKeyboardKey.pageDown): _next,
        const SingleActivator(LogicalKeyboardKey.arrowUp): _previous,
        const SingleActivator(LogicalKeyboardKey.pageUp): _previous,
      },
      child: Focus(
        autofocus: true,
        child: DefaultTextStyle.merge(
          style: const TextStyle(color: venomNightTextColor),
          child: Stack(
            children: [
              Positioned.fill(
                child: SingleChildScrollView(
                  controller: _scroll,
                  // 보이지 않는 장면의 버튼에 Tab이 가면 화면이 끌려가므로 지금 장면만 초점을 받는다
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ExcludeFocus(
                        excluding: _index != 0,
                        child: _InputsScene(admin: admin),
                      ),
                      _StillScene(admin: admin),
                      _Page(child: _Evidence(admin: admin)),
                      ExcludeFocus(
                        excluding: !last,
                        child: _Page(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _Safeguards(admin: admin),
                              SizedBox(height: isNarrow(context) ? 48 : 80),
                              const _Finale(),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 24,
                child: Center(
                  child: _StopButtons(
                    nextLabel: last ? '처음으로' : _stops[_index + 1].name,
                    last: last,
                    onPrevious: _atTop ? null : _previous,
                    onNext: last ? () => _goTo(0) : _next,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 화면 아래 가운데 [이전]·[다음] 버튼. 다음 버튼에는 다음 장면 이름을 적는다.
/// 밝은 장면과 어두운 장면 위에 모두 뜨므로 짙은 남색 바탕에 흰 글자로 둔다.
class _StopButtons extends StatelessWidget {
  const _StopButtons({required this.nextLabel, required this.last, required this.onPrevious, required this.onNext});

  final String nextLabel;
  final bool last;
  final VoidCallback? onPrevious; // 첫 장면이면 없다
  final VoidCallback onNext;

  /// 버튼이 차지하는 아래쪽 높이 (본문이 가려지지 않게 비운다).
  static const space = 96.0;

  @override
  Widget build(BuildContext context) {
    final style = FilledButton.styleFrom(
      backgroundColor: const Color(0xFF2F2A4D).withValues(alpha: 0.94),
      foregroundColor: Colors.white,
      side: BorderSide(color: Colors.white.withValues(alpha: 0.28)),
      minimumSize: const Size(0, 52),
      elevation: 6,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 10,
      children: [
        if (onPrevious != null)
          Tooltip(
            message: '이전',
            child: FilledButton(
              onPressed: onPrevious,
              style: style.copyWith(
                shape: const WidgetStatePropertyAll(CircleBorder()),
                padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                fixedSize: const WidgetStatePropertyAll(Size(52, 52)),
              ),
              child: const Icon(Icons.keyboard_arrow_up_rounded, size: 26, semanticLabel: '이전'),
            ),
          ),
        FilledButton(
          onPressed: onNext,
          style: style.copyWith(
            shape: const WidgetStatePropertyAll(StadiumBorder()),
            padding: const WidgetStatePropertyAll(EdgeInsets.fromLTRB(24, 0, 16, 0)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              Text(nextLabel),
              // 화살표가 위아래로 살짝 움직여 누를 곳을 알린다
              Ambient(
                period: const Duration(milliseconds: 1800),
                builder: (_, t, child) =>
                    Transform.translate(offset: Offset(0, 3 * math.sin(math.pi * 2 * t)), child: child),
                child: Icon(last ? Icons.vertical_align_top_rounded : Icons.keyboard_arrow_down_rounded, size: 24),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 창 하나를 채우는 한 쪽. 내용은 가운데에 두고, 작은 창에서 넘치면 이 쪽 안을 먼저 스크롤한다.
class _Page extends StatelessWidget {
  const _Page({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: MediaQuery.sizeOf(context).height,
    child: Padding(
      padding: EdgeInsets.only(top: topBarHeight(context) + 16, bottom: _StopButtons.space),
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: _Inner(child: child),
          ),
        ),
      ),
    ),
  );
}

/// 본문 폭(최대 1152)과 좌우 여백.
class _Inner extends StatelessWidget {
  const _Inner({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(horizontal: isNarrow(context) ? 16 : 40),
    child: Center(
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1152), child: child),
    ),
  );
}

/// 작은 소제목.
class _Kicker extends StatelessWidget {
  /// 소제목은 모두 같은 크기(20)다.
  const _Kicker(this.text, {this.light = false});

  final String text;
  final bool light; // 밝은 바탕 위

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      fontSize: 20,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.8,
      color: light ? venomAccentColor : venomAccentLightColor,
    ),
  );
}

/// 문장마다 한 줄로 보인다. 한 문장 안에서는 줄을 바꾸지 않고, 폭이 모자라면 그 줄만 살짝 작게 줄인다.
Widget _sentences(List<String> sentences, TextStyle style) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  mainAxisSize: MainAxisSize.min,
  children: [
    for (final line in sentences)
      FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Text(line, style: style, maxLines: 1, softWrap: false),
      ),
  ],
);

/// 강조 단어에 보라→모브 그라데이션을 입힌 큰 제목.
Widget _gradientTitle(String plain, String accent, {required double size, required Color color}) => Text.rich(
  TextSpan(
    children: [
      TextSpan(text: plain),
      TextSpan(
        text: accent,
        style: TextStyle(
          foreground: Paint()
            ..shader = const LinearGradient(colors: [venomAccentColor, venomAccentPinkColor])
                .createShader(Rect.fromLTWH(0, 0, size * accent.length * 0.9, size)),
        ),
      ),
    ],
  ),
  textAlign: TextAlign.center,
  style: TextStyle(
    fontSize: size,
    fontWeight: FontWeight.w600,
    height: 1.15,
    letterSpacing: -size * 0.03,
    color: color,
  ),
);

/// 꼬리표 한 개: 아이콘 동그라미 + 제목 + 한 줄 설명.
class _Callout extends StatelessWidget {
  const _Callout({required this.icon, required this.title, required this.text, required this.light});

  final IconData icon;
  final String title;
  final String text;
  final bool light;

  @override
  Widget build(BuildContext context) {
    final accent = light ? venomAccentColor : venomAccentLightColor;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 10,
      children: [
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: accent.withValues(alpha: 0.6)),
          ),
          child: Icon(icon, size: 15, color: accent),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  color: light ? venomInkColor : venomNightTextColor,
                ),
              ),
              _WordWrap(
                text,
                style: TextStyle(fontSize: 14, height: 1.55, color: light ? venomInkSubColor : venomNightSubColor),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

typedef _CalloutData = ({IconData icon, String title, String text});

/// 한글 문장을 띄어쓰기에서만 줄바꿈한다. 단어마다 따로 놓고 [Wrap]으로 잇는다.
/// [keepWords]의 줄바꿈 금지 문자(U+2060)는 G마켓 산스에 없어서, 웹에서 처음 그릴 때 대체 글꼴을 받아 오는 동안
/// 글자가 깨져 보였다가 풀린다. 움직이며 나타나는 이 화면의 글에는 이것을 쓴다.
class _WordWrap extends StatelessWidget {
  const _WordWrap(this.text, {required this.style});

  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => Semantics(
    label: text,
    child: ExcludeSemantics(
      child: Wrap(
        spacing: (style.fontSize ?? 14) * 0.28,
        children: [for (final word in text.split(' ')) Text(word, style: style)],
      ),
    ),
  );
}

/// 꼬리표들을 장면 위에 놓는다. 넓은 화면은 [anchors] 자리에서 [targets]로 선을 긋고,
/// 좁은 화면은 장면 아래쪽에 차례로 쌓는다.
Widget _callouts({
  required Size view,
  required List<_CalloutData> items,
  required List<double> progress,
  required List<Offset> anchors,
  required List<Offset> targets,
  required bool light,
}) {
  final narrow = view.width < 900;
  final color = light ? venomAccentColor : venomAccentLightColor;
  if (narrow) {
    return Positioned(
      left: 16,
      right: 16,
      bottom: _StopButtons.space,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 14,
        children: [
          for (final (i, c) in items.indexed)
            Opacity(
              opacity: progress[i],
              child: Transform.translate(
                offset: Offset(0, 16 * (1 - progress[i])),
                child: _Callout(icon: c.icon, title: c.title, text: c.text, light: light),
              ),
            ),
        ],
      ),
    );
  }
  return Positioned.fill(
    child: Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: CalloutLinesPainter([
                for (var i = 0; i < items.length; i++) (from: anchors[i], to: targets[i], progress: progress[i]),
              ], color: color),
            ),
          ),
        ),
        for (final (i, c) in items.indexed)
          Positioned(
            // 왼쪽 꼬리표는 선 시작점 왼편에, 오른쪽 꼬리표는 오른편에 둔다
            left: anchors[i].dx < targets[i].dx ? anchors[i].dx - 282 : anchors[i].dx + 12,
            top: anchors[i].dy - 16,
            width: 270,
            child: Opacity(
              opacity: progress[i],
              child: _Callout(icon: c.icon, title: c.title, text: c.text, light: light),
            ),
          ),
      ],
    ),
  );
}

// ───────────────────────── 0. 첫 화면 (design_pic) ─────────────────────────

/// 첫 화면 글(왼쪽)과 후보 확인 유리판(오른쪽). 배경은 [_PhotoBackdrop]이 깐다.
/// [exit] 0→1이면 글은 왼쪽으로, 유리판은 오른쪽으로 빠지며 사라진다.
class _Hero extends StatefulWidget {
  const _Hero({required this.admin, this.exit = 0});

  final bool admin;
  final double exit;

  @override
  State<_Hero> createState() => _HeroState();
}

class _HeroState extends State<_Hero> with SingleTickerProviderStateMixin {
  late final _intro = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (reduceMotion(context)) {
      _intro.value = 1;
    } else if (_intro.isDismissed) {
      _intro.forward();
    }
  }

  @override
  void dispose() {
    _intro.dispose();
    super.dispose();
  }

  /// [i]번째 줄이 흐릿한 데서 또렷해지며 떠오른다.
  Widget _stagger(int i, Widget child) {
    final a = CurvedAnimation(
      parent: _intro,
      curve: Interval(i * 0.1, math.min(1, i * 0.1 + 0.55), curve: Curves.easeOutCubic),
    );
    return AnimatedBuilder(
      animation: a,
      builder: (context, child) => Opacity(
        opacity: a.value,
        child: Transform.translate(
          offset: Offset(0, 24 * (1 - a.value)),
          child: a.value > 0.98
              ? child
              : ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 8 * (1 - a.value), sigmaY: 8 * (1 - a.value)),
                  child: child,
                ),
        ),
      ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final narrow = isNarrow(context);
    final wide = MediaQuery.sizeOf(context).width >= 1100;
    final admin = widget.admin;
    final text = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _stagger(
          0,
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: picAccentColor, borderRadius: BorderRadius.circular(pillRadius)),
                child: const Text(
                  'CCTV',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Colors.white, letterSpacing: 0.4),
                ),
              ),
              Text(
                admin ? '주차장 관리자 안내' : '사건 관계자 안내',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: picTextColor),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        _stagger(
          1,
          Text(
            '몇 시간의 CCTV,\n그 순간만\n골라냅니다',
            style: TextStyle(
              fontSize: narrow ? 44 : 76,
              fontWeight: FontWeight.w700,
              height: 1.12,
              letterSpacing: narrow ? -1.4 : -2.6,
              color: picTextColor,
            ),
          ),
        ),
        const SizedBox(height: 24),
        _stagger(
          2,
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: _sentences([
              '주차장 CCTV 영상의 개인정보를 가린 뒤 물피도주 후보 구간을 선별합니다.',
              admin ? '최종 판단은 관리자가 합니다.' : '후보 영상은 관리자와 함께 확인합니다.',
            ], TextStyle(fontSize: 15, height: 1.75, color: picTextColor.withValues(alpha: 0.82))),
          ),
        ),
        const SizedBox(height: 32),
        _stagger(3, _PinkButton(label: '사건 목록으로', onPressed: () => context.go('/videos'))),
      ],
    );
    final exit = Curves.easeInCubic.transform(widget.exit);
    return Padding(
      padding: EdgeInsets.fromLTRB(narrow ? 16 : 56, topBarHeight(context) + 24, narrow ? 16 : 56, 64),
      child: Row(
        children: [
          Expanded(
            child: Opacity(
              opacity: 1 - exit,
              child: Transform.translate(
                offset: Offset(-120 * exit, 0),
                child: Align(alignment: Alignment.centerLeft, child: text),
              ),
            ),
          ),
          if (wide) ...[
            const SizedBox(width: 40),
            Opacity(
              opacity: 1 - exit,
              child: Transform.translate(offset: Offset(120 * exit, 0), child: const _CandidatePanel()),
            ),
          ],
        ],
      ),
    );
  }
}

/// 분홍 알약 버튼. 오른쪽에 흰 동그라미 화살표.
class _PinkButton extends StatelessWidget {
  const _PinkButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
    onPressed: onPressed,
    style: FilledButton.styleFrom(
      backgroundColor: picAccentColor,
      foregroundColor: Colors.white,
      padding: const EdgeInsets.fromLTRB(22, 6, 6, 6),
      minimumSize: const Size(0, 48),
      shadowColor: picAccentColor,
      elevation: 8,
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 14,
      children: [
        Text(label),
        Container(
          width: 34,
          height: 34,
          decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.white),
          child: const Icon(Icons.arrow_forward_rounded, size: 18, color: picAccentColor),
        ),
      ],
    ),
  );
}

/// 오른쪽 유리판: 후보 확인 화면 미리보기. 미끄러져 들어와 머물다 흐려지며 사라지기를 되풀이한다.
class _CandidatePanel extends StatelessWidget {
  const _CandidatePanel();

  static const _rows = [
    (time: '19:12:40', score: 0.42),
    (time: '19:41:07', score: 0.91),
    (time: '20:03:15', score: 0.63),
    (time: '20:27:52', score: 0.88),
    (time: '20:48:31', score: 0.35),
  ];

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Ambient(
      period: const Duration(seconds: 9),
      builder: (context, t, child) {
        // 0~0.12 들어옴 · ~0.86 머묾 · ~1 흐려지며 사라짐
        final enter = Curves.easeOutCubic.transform((t / 0.12).clamp(0.0, 1.0));
        final leave = Curves.easeInCubic.transform(((t - 0.86) / 0.14).clamp(0.0, 1.0));
        final shown = enter * (1 - leave);
        return Opacity(
          opacity: shown,
          child: Transform.translate(
            offset: Offset(60 * (1 - enter) - 20 * leave, 0),
            child: leave < 0.01
                ? _panel(t)
                : ImageFiltered(
                    imageFilter: ImageFilter.blur(sigmaX: 10 * leave, sigmaY: 10 * leave),
                    child: _panel(t),
                  ),
          ),
        );
      },
    ),
  );

  Widget _panel(double t) {
    // 머무는 동안 위에서부터 한 줄씩 훑고, 두 번째 줄(점수 0.91)이 [찾음]으로 고정된다
    final scan = ((t - 0.15) / 0.5).clamp(0.0, 1.0) * _rows.length;
    final found = t > 0.5;
    // 뒤를 흐리는 BackdropFilter는 스크롤할 때 무거워서 빼고, 조금 더 진한 유리로 대신한다
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: ColoredBox(
        color: const Color(0xFF16141A).withValues(alpha: 0.35),
        child: Container(
          width: 420,
          padding: const EdgeInsets.all(20),
          decoration: darkGlass(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(shape: BoxShape.circle, color: picAccentLightColor),
                  ),
                  const SizedBox(width: 8),
                  const Text('후보 확인', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  const Spacer(),
                  const Text('CH01.mp4', style: TextStyle(fontSize: 12, color: picSubColor)),
                ],
              ),
              const SizedBox(height: 14),
              const Divider(height: 1, color: picLineColor),
              const SizedBox(height: 10),
              for (final (i, r) in _rows.indexed)
                _row(index: i, time: r.time, score: r.score, lit: (scan - i).clamp(0.0, 1.0), found: found && i == 1),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row({
    required int index,
    required String time,
    required double score,
    required double lit,
    required bool found,
  }) {
    final accent = found ? picAccentLightColor : picTextColor.withValues(alpha: 0.35 + 0.4 * lit);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: found ? picAccentColor.withValues(alpha: 0.16) : Colors.white.withValues(alpha: 0.03 + 0.03 * lit),
        border: Border.all(color: found ? picAccentLightColor.withValues(alpha: 0.7) : Colors.transparent),
      ),
      child: Row(
        children: [
          Container(
            width: 64,
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              gradient: const LinearGradient(colors: [Color(0xFF2A2430), Color(0xFF1A171D)]),
            ),
            child: CustomPaint(painter: BracketPainter(accent)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 6,
              children: [
                Text(
                  '후보 ${(index + 1).toString().padLeft(2, '0')}  ·  $time',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: picTextColor.withValues(alpha: 0.6 + 0.4 * lit),
                  ),
                ),
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: SizedBox(
                    height: 3,
                    child: Stack(
                      children: [
                        const Positioned.fill(child: ColoredBox(color: picLineColor)),
                        FractionallySizedBox(
                          widthFactor: score * lit,
                          child: ColoredBox(color: found ? picAccentLightColor : picSubColor),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (found)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(color: picAccentColor, borderRadius: BorderRadius.circular(pillRadius)),
              child: const Text(
                '찾음',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.white),
              ),
            )
          else
            Text(
              (score * lit).toStringAsFixed(2),
              style: TextStyle(fontSize: 12, color: picTextColor.withValues(alpha: 0.4 + 0.4 * lit)),
            ),
        ],
      ),
    );
  }
}

// ───────────────────────── 1. 밝은 장면: 주차장 ─────────────────────────

typedef _Pose = ({Offset at, double angle, double scale});

/// 주차 칸에서 앞으로 빠져나와 꺾어 달리는 차의 자리. [t] 0→1로 [start]에서 칸 앞 통로([laneY])로 내려온 뒤
/// 통로를 따라 [endX]까지 간다. 차 머리는 진행 방향을 본다(0 앞모습 = 아래로, -90 오른쪽, 90 왼쪽).
/// 앞으로 나올수록(화면 아래) 조금 커진다.
_Pose _pullOut({
  required Offset start,
  required double startAngle,
  required double laneY,
  required double endX,
  required double t,
}) {
  final y = start.dy + (1 - (1 - t) * (1 - t)) * (laneY - start.dy);
  final heading = -math.atan2(t * (endX - start.dx), (1 - t) * (laneY - start.dy)) * 180 / math.pi;
  return (
    at: Offset(start.dx + t * t * (endX - start.dx), y),
    angle: startAngle + (heading - startAngle) * ramp(0, 0.05, t),
    scale: 1 + 0.12 * (y - start.dy) / (laneY - start.dy),
  );
}

/// 주차장에서 일어나는 사건 하나의 꼬리표: 부딪힌 자리 [hit]에 점 → [anchor]까지 선 → 글.
/// [at]은 사건 구간(0~1) 안에서 부딪히는 때, [right]면 글을 anchor 오른쪽에 둔다.
typedef _LotEvent = ({
  Offset hit,
  Offset anchor,
  double at,
  double s,
  bool right,
  IconData icon,
  String title,
  String text,
});

/// 첫 화면부터 주차장까지 한 장면. 내려가는 동안 화면에 붙어 있다. 버튼으로는 주차와 사건 넷을 한 사이클(주차장)로 넘긴다.
/// 1) 주차: 사진 첫 화면 → 왼쪽 글·오른쪽 유리판이 양옆으로 빠지고, 사진이 흐려진다.
///    흰빛 라벤더·분홍 바탕에 주차장(연보라 선 5칸, 양옆 4칸에 회색 차)이 그려지고,
///    3D 차가 멀리 뒤쪽에서 작게 나타나 달려오다가, 방향을 바로잡고 속도를 줄이며 가운데 빈 칸에 주차한다.
/// 2) 사건 넷: 내 차가 서면 곧이어 사건 넷이 차례로 일어난다. 부딪힌 자리에 점 → 선 → 꼬리표 글이 붙는다.
///    다음 사건이 시작되면 앞 사건의 사람·문은 사라지고, 점·선·꼬리표 글은 사이클 끝까지 남는다.
///    차량 충돌(오른쪽 두 번째 차가 왼쪽으로 빠져나가며 앞 범퍼를 스침) · 문콕(왼쪽 두 번째 차에서 사람이 내리며 문이 닿음) ·
///    직접 파손(빈 칸에 선 사람이 발로 참) · 낯선 물체 접근(축구공이 앞쪽에서 굴러와 부딪힘).
/// 3) 꼬리표가 걷히고 내 차가 빠져나와 오른쪽으로 달려 나가며 어두운 장면으로 넘어간다.
class _InputsScene extends StatelessWidget {
  const _InputsScene({required this.admin});

  final bool admin;

  /// 사이클 경계 (창 높이 단위로 내려온 만큼). 주차까지 → 사건 넷 → 내 차가 나가며 어두워짐.
  static const parkEnd = 1.5;

  /// 사건마다 움직임 길이. 문콕·직접 파손은 사람이 움직이므로 더 길고 천천히
  static const _eventLengths = [0.6, 0.9, 0.9, 0.6];

  /// 사건마다 시작하는 때. 앞 사건의 글이 다 뜨자마자 다음 사건이 시작한다 (움직임은 겹치지 않고 빈 시간만 줄인다).
  /// 글이 다 뜨는 때는 사건 안에서 차량 충돌 약 0.85 · 문콕 0.65 · 직접 파손 0.79다.
  /// 문콕은 사람이 내린 뒤 조금 더 머물도록 0.8에, 직접 파손은 0.83에 다음 사건을 시작한다
  static const _eventStarts = [0.0, 0.6 * 0.85, 0.6 * 0.85 + 0.9 * 0.8, 0.6 * 0.85 + 0.9 * 0.8 + 0.9 * 0.83];
  static const eventsEnd = parkEnd + 0.6 * 0.85 + 0.9 * 0.8 + 0.9 * 0.83 + 0.6;
  static const _exitEnd = eventsEnd + 1.0; // 내 차를 따라 시점이 오른쪽으로 옮겨 가는 구간
  static const length = _exitEnd + 1; // 창 높이의 몇 배 동안 붙어 있는지

  static const _carAspect = TurntableCar.aspect; // 3D 차 프레임 (assets/images/car3d)
  static const _carFrontShare = 0.37; // 프레임 폭에서 앞모습 차가 차지하는 비율
  static const _slots = 5;
  static const _middle = 2; // 내 차가 들어갈 칸
  /// 주차 칸 폭과 바퀴 닿는 높이. 창 크기만으로 정해진다 (정지 장면이 넘겨받는 차 자리도 이것으로 잰다).
  static ({double slotW, double groundY}) _lot(Size view) {
    final farSlot = (view.width < 900 ? 60.0 : 100.0) * 0.75 * 1.25 * 2.6 * _carFrontShare / 0.55;
    final zoomTo = (view.width * 0.86 / (farSlot * _slots)).clamp(1.0, 1.6);
    return (slotW: math.min(farSlot * zoomTo, (view.width - 24) / _slots), groundY: view.height * 0.58);
  }

  /// 장면이 끝날 때 내 차의 자리(가운데)와 폭. 오른쪽을 본 채 어두운 화면 가운데에 멈춰 있다.
  /// 정지 장면은 이 자리에서 차를 넘겨받아 CCTV 장면 속 자리로 옮긴다.
  /// 정지 장면 상자에 들어갈 차보다 크면, 시점을 따라가는 동안 그 크기로 서서히 줄여 둔다 (넘겨받을 때 크기가 바뀌지 않게).
  static ({Offset center, double width}) handOffCar(BuildContext context, Size view) {
    final lot = _lot(view);
    final parkedW = lot.slotW * 0.55 / _carFrontShare;
    final imgH = parkedW / _carAspect;
    final laneY = lot.groundY - imgH * 0.46 + imgH * 0.62;
    final natural = parkedW * 1.06 * 1.12;
    return (center: Offset(view.width / 2, laneY), width: math.min(natural, _StillScene.carWidthFor(context, view)));
  }

  /// 주차장에서 나온 내 차 폭(줄이기 전).
  static double _naturalOutWidth(Size view) => _lot(view).slotW * 0.55 / _carFrontShare * 1.06 * 1.12;

  static const _leaver = 3; // 차량 충돌 때 빠져나가는 차 (오른쪽 두 번째)
  static const _doorCar = 1; // 문콕 차 (왼쪽 두 번째)

  @override
  Widget build(BuildContext context) {
    return StickyScene(
      length: length,
      handOff: true, // 어두워지면 밀려 올라가지 않고 곧바로 정지 장면이 이어진다
      builder: (context, scroll, view) {
        final w = view.width;
        final h = view.height;
        final narrow = w < 900;
        final at = scroll * (length - 1); // 창 높이 단위로 내려온 만큼
        // 주차 사이클은 예전 진행도(0~0.47)의 값을 그대로 쓴다
        final p = (at / parkEnd).clamp(0.0, 1.0) * 0.47;

        final ex = ((at - eventsEnd) / (_exitEnd - eventsEnd)).clamp(0.0, 1.0);
        // 사건 i의 진행도
        double slice(int i) => ((at - parkEnd - _eventStarts[i]) / _eventLengths[i]).clamp(0.0, 1.0);

        // 1) 첫 화면이 걷히고 사진이 흐려진다
        final exit = ramp(0.02, 0.14, p);
        final blur = ramp(0.08, 0.22, p);
        // 바탕과 주차장이 떠오르고, 차가 뒤쪽에서 달려와 가운데 칸에 주차한다
        final bgIn = ramp(0.16, 0.30, p);
        final lot = ramp(0.20, 0.32, p);
        final arrive = ((p - 0.24) / 0.21).clamp(0.0, 1.0);
        final fade = 1 - ramp(0, 0.3, ex); // 3) 사건 표시와 제목이 걷힌다
        final titleIn = ramp(0.26, 0.36, p) * fade;
        final dark = ramp(0.55, 0.95, ex);

        // 주차장이 가운데를 꽉 채운다 (칸 5개가 창 폭의 86%, 뒤쪽 끝은 제목 바로 아래).
        // 차(앞모습)가 칸 폭의 약 60%를 채운다
        final lotSize = _lot(view);
        final slotW = lotSize.slotW;
        final parkedW = slotW * 0.55 / _carFrontShare;
        final cx = w / 2;
        final groundY = lotSize.groundY;
        final backY = groundY - slotW * 0.85;
        final frontY = groundY + slotW * 0.40;
        // 칸은 뒤로 갈수록 가운데로 모인다. 차 몸통 높이의 칸 가운데에 세운다
        double slotX(int i) =>
            cx + (i - _middle) * slotW * (ParkingLotPainter.narrowing + (1 - ParkingLotPainter.narrowing) * 0.4);
        // 비스듬히 보이는 양옆 칸 방향에 맞춰 차도 돌린다: 가운데에서 한 칸 멀어질 때마다 8°
        double slotAngle(int i) => -(i - _middle) * 8.0;
        final imgH = parkedW / _carAspect;
        final parkCenterY = groundY - imgH * 0.46;
        final laneY = parkCenterY + imgH * 0.62; // 칸 앞 통로 (내 차가 나갈 때)
        final leaverLaneY = parkCenterY + imgH * 0.74; // 빠져나가는 옆 차는 내 차에서 조금 떨어져 지나간다
        final myParkedW = parkedW * 1.06; // 가운데 내 차는 다른 차보다 아주 조금 크게
        final myHalf = myParkedW * _carFrontShare / 2; // 앞모습 내 차 반폭

        // 내 차: 거리 9 → 1로 다가오고(끝으로 갈수록 속도를 줄인다), 크기와 바닥 위치는 거리에 반비례한다
        final near = 1 / (1 + 8 * (1 - Curves.easeOutQuad.transform(arrive)));
        final horizon = h * 0.26; // 멀리 있을 때 바퀴가 놓이는 높이 (주차장 뒤쪽보다 조금 위)
        // 오른쪽 뒤에서 비스듬히 들어와 칸에 닿기 전에 가운데 줄로 맞춘다
        final sideways = slotW * 5 * (1 - ramp(0, 0.75, arrive)) * near;
        final steer = 30 * (1 - ramp(0.3, 0.8, arrive));
        final landedW = myParkedW * near;
        final landedY = horizon + (groundY - horizon) * near - (groundY - parkCenterY) * near;

        // 사건 1 차량 충돌: 오른쪽 두 번째 차가 앞으로 빠져나와 왼쪽으로 꺾어 달리며 내 차 앞 오른쪽 모서리를 스친다
        final s1 = slice(0);
        _Pose leaver(double t) => _pullOut(
          start: Offset(slotX(_leaver), parkCenterY),
          startAngle: slotAngle(_leaver),
          laneY: leaverLaneY,
          endX: -parkedW,
          t: t,
        );
        final leaverT = Curves.easeInQuad.transform((s1 / 0.7).clamp(0.0, 1.0));
        final hitNear = Offset(cx + myHalf * 0.85, parkCenterY + imgH * 0.3);
        var nearT = 1.0;
        for (var k = 0; k <= 60; k++) {
          final c = leaver(k / 60);
          final reach = parkedW * c.scale * (0.19 + 0.26 * math.sin(c.angle * math.pi / 180).abs());
          if (c.at.dx - reach <= hitNear.dx) {
            nearT = k / 60;
            break;
          }
        }
        final nearAt = 0.7 * math.sqrt(nearT); // leaverT = (s1 / 0.7)² 이므로

        // 사건 2 문콕: 왼쪽 두 번째 차의 오른쪽 문이 열려 내 차 왼쪽에 닿고, 그 문으로 사람이 내린다
        final s2 = slice(1);
        final doorHinge = slotX(_doorCar) + parkedW * _carFrontShare / 2 * 0.95;
        final hitDoor = Offset(cx - myHalf * 0.97, parkCenterY + imgH * 0.08);
        final doorOpen = Curves.easeOutCubic.transform(ramp(0.10, 0.35, s2));
        final rider = ramp(0.35, 0.6, s2);

        // 사건 3 직접 파손: 비어 있는 오른쪽 두 번째 칸에 사람이 걸어와 내 차 오른쪽을 발로 찬다
        final s3 = slice(2);
        final personH = imgH * 0.62;
        final legLen = personH * 0.45;
        final feetY = groundY - imgH * 0.04;
        final hitKick = Offset(cx + myHalf * 0.97, feetY - legLen * 0.464);
        final kickerX =
            hitKick.dx + legLen * 0.844 + slotW * 0.4 * (1 - Curves.easeOut.transform((s3 / 0.35).clamp(0.0, 1.0)));
        final leg = s3 < 0.41
            ? math.pi *
                  (0.5 - 0.12 * ramp(0.28, 0.41, s3)) // 걸어오며 곧바로 다리를 뒤로 젖힌다
            : s3 < 0.49
            ? math.pi *
                  (0.38 + 0.44 * Curves.easeIn.transform(ramp(0.41, 0.49, s3))) // 앞으로 찬다
            : math.pi * (0.82 - 0.32 * ramp(0.49, 0.63, s3)); // 내린다

        // 사건 4 낯선 물체 접근: 축구공이 앞쪽(화면 아래)에서 굴러와 내 차 앞 범퍼에 부딪혀 조금 튕겨 나온다
        final s4 = slice(3);
        final ballR = imgH * 0.09;
        final ballHit = Offset(cx - myHalf * 0.25, feetY - ballR);
        final ballStart = Offset(cx - slotW * 0.9, h + imgH * 0.4);
        final roll = Curves.easeOut.transform((s4 / 0.5).clamp(0.0, 1.0));
        final rebound = Curves.easeOut.transform(ramp(0.5, 0.75, s4));
        final ball = Offset.lerp(ballStart, ballHit, roll)! + Offset(-slotW * 0.05, imgH * 0.15) * rebound;
        final ballSize = ballR * 3.3 + (ballR - ballR * 3.3) * roll + ballR * 0.12 * rebound;
        final hitBall = Offset(ballHit.dx, ballHit.dy - ballR * 0.8);

        // 부딪힐 때마다 내 차가 흔들린다
        double shake(double s, double at, double amp) {
          final b = ramp(at, at + 0.12, s);
          return b > 0 && b < 1 ? amp * math.sin(b * math.pi * 6) * (1 - b) : 0;
        }

        final jolt = shake(s1, nearAt, 3) + shake(s2, 0.35, 2) + shake(s3, 0.49, 4) + shake(s4, 0.5, 2);

        // 3) 내 차가 앞으로 빠져나와 오른쪽으로 꺾어 달린다. 시점이 차를 따라가 차가 화면 가운데에 오고,
        //    주차장(칸·서 있는 차)은 왼쪽으로 흘러 나간다. 차는 오른쪽을 본 채 어두운 화면 가운데에 멈춘다
        final myOut = _pullOut(
          start: Offset(cx, parkCenterY),
          startAngle: 0,
          laneY: laneY,
          endX: cx + slotW * 1.6,
          t: Curves.easeIn.transform(ramp(0.05, 0.4, ex)),
        );
        final worldX = myOut.at.dx + w * 1.4 * Curves.easeInOutSine.transform(ramp(0.3, 1.0, ex)); // 주차장 기준 위치
        final pan = (worldX - cx) * Curves.easeInOut.transform(ramp(0.2, 0.65, ex)); // 시점이 옮겨 간 만큼
        // 시점을 따라가는 동안 정지 장면 상자에 맞는 크기로 서서히 줄인다
        final shrink = handOffCar(context, view).width / _naturalOutWidth(view);
        final carW = landedW * myOut.scale * (1 + (shrink - 1) * Curves.easeInOut.transform(ramp(0.45, 0.95, ex)));
        final carX = (ex > 0 ? worldX - pan : cx + sideways) + jolt;
        final carY = ex > 0 ? myOut.at.dy : landedY;
        final carAngle = ex > 0 ? myOut.angle : steer;
        final side = math.sin(carAngle * math.pi / 180).abs(); // 옆모습일수록 1

        final events = <_LotEvent>[
          (
            hit: hitNear,
            anchor: Offset(cx + slotW * 1.25, backY - 30),
            at: nearAt,
            s: s1,
            right: true,
            icon: Icons.car_crash_rounded,
            title: '차량 충돌',
            text: '움직이는 차가 들이받은 순간을 찾습니다.',
          ),
          (
            hit: hitDoor,
            anchor: Offset(cx - slotW * 1.25, backY - 30),
            at: 0.35,
            s: s2,
            right: false,
            icon: Icons.sensor_door_rounded,
            title: '문콕',
            text: '옆 차 문이 열리며 차량에 부딪힌 장면을 찾아드립니다.',
          ),
          (
            hit: hitKick,
            anchor: Offset(cx + slotW * 1.6, frontY + slotW * 0.3),
            at: 0.49,
            s: s3,
            right: true,
            icon: Icons.directions_walk_rounded,
            title: '직접 파손',
            text: '누군가 내 차에 손대거나 발로 찬 순간을 찾아냅니다.',
          ),
          (
            hit: hitBall,
            anchor: Offset(cx - slotW * 1.6, frontY + slotW * 0.3),
            at: 0.5,
            s: s4,
            right: false,
            icon: Icons.sports_soccer_rounded,
            title: '낯선 물체 접근',
            text: '사람이나 차가 아닌 물체가 내 차에 다가와 닿은 순간을 찾을 수 있습니다.',
          ),
        ];
        // 다음 사건이 시작되면 앞 사건의 사람·문은 사라진다. 점·선·글은 내 차가 나갈 때까지 남는다
        double gone(int i) => i < 3 ? 1 - ramp(0, 0.12, slice(i + 1)) : fade;
        double dotOf(int i) => ramp(events[i].at, events[i].at + 0.06, events[i].s) * fade;
        double lineOf(int i) => narrow ? 0 : ramp(events[i].at + 0.06, events[i].at + 0.20, events[i].s) * fade;
        double labelOf(int i) => ramp(events[i].at + 0.20, events[i].at + 0.30, events[i].s) * fade;
        Widget label(int i) => Opacity(
          opacity: labelOf(i),
          child: Transform.translate(
            offset: Offset(0, 10 * (1 - labelOf(i))),
            child: _Callout(icon: events[i].icon, title: events[i].title, text: events[i].text, light: true),
          ),
        );

        Widget car({
          required double x,
          required double y,
          required double width,
          required double angle,
          bool grey = false,
        }) {
          final image = TurntableCar(angle: angle);
          return Positioned(
            left: x - width / 2,
            top: y - width / _carAspect / 2,
            width: width,
            height: width / _carAspect,
            child: IgnorePointer(
              child: grey
                  ? Opacity(
                      opacity: lot,
                      child: ColorFiltered(colorFilter: _greyCar, child: image),
                    )
                  : image,
            ),
          );
        }

        final rise = 40 * (1 - lot); // 주차장이 아래에서 떠오른다

        return ClipRect(
          child: Stack(
            children: [
              // 첫 화면 사진: 점점 흐려지고 어두워진다 (바탕이 다 덮으면 그리지 않는다)
              if (bgIn < 1)
                Positioned.fill(
                  child: RepaintBoundary(
                    child: blur < 0.01
                        ? const _PhotoBackdrop()
                        : ImageFiltered(
                            imageFilter: ImageFilter.blur(sigmaX: 14 * blur, sigmaY: 14 * blur),
                            child: const _PhotoBackdrop(),
                          ),
                  ),
                ),
              // 흰빛 바탕: 앱의 보라(venomAccentColor)·분홍(picAccentColor)을 흰색에 아주 조금씩 섞었다
              if (bgIn > 0)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Opacity(
                      opacity: bgIn,
                      child: Ambient(
                        period: const Duration(seconds: 16),
                        builder: (_, t, _) => DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: RadialGradient(
                              center: Alignment(-0.6 + 0.3 * math.sin(math.pi * 2 * t), -0.8),
                              radius: 1.4,
                              colors: const [
                                Color(0xFFF6F1FA), // 보라 5%
                                Color(0xFFFEFCFE),
                                Color(0xFFFBF1F6), // 분홍 5%
                              ],
                              stops: const [0, 0.5, 1],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              // 주차 칸 5개 (노란 선)
              if (lot > 0)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Opacity(
                      opacity: lot,
                      child: Transform.translate(
                        offset: Offset(0, rise),
                        child: CustomPaint(
                          painter: ParkingLotPainter(
                            center: Offset(cx - pan, groundY),
                            slotWidth: slotW,
                            slots: _slots,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              // 양옆 칸에 서 있는 회색 차 (빠져나가는 차는 내 차 위에 따로 그린다)
              if (lot > 0)
                for (var i = 0; i < _slots; i++)
                  if (i != _middle && i != _leaver)
                    car(x: slotX(i) - pan, y: parkCenterY + rise, width: parkedW, angle: slotAngle(i), grey: true),
              // 문콕: 사람이 먼저(문 뒤), 문이 그 위
              if (s2 > 0 && gone(1) > 0)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _LotActorsPainter(
                        fade: gone(1),
                        personH: personH,
                        rider: (feet: Offset(doorHinge + (hitDoor.dx - doorHinge) * 0.45 * rider, feetY), show: rider),
                        door: (
                          hinge: doorHinge,
                          top: parkCenterY - imgH * 0.06,
                          bottom: parkCenterY + imgH * 0.24,
                          reach: hitDoor.dx - doorHinge,
                          open: doorOpen,
                        ),
                      ),
                    ),
                  ),
                ),
              // 첫 화면 글과 유리판: 양옆으로 빠진다
              Positioned.fill(
                child: IgnorePointer(
                  ignoring: exit > 0.5,
                  child: _Hero(admin: admin, exit: exit),
                ),
              ),
              // 주차장 제목
              Positioned(
                left: 16,
                right: 16,
                top: h * (narrow ? 0.12 : 0.13),
                child: Opacity(
                  opacity: titleIn,
                  child: Transform.translate(
                    offset: Offset(0, 30 * (1 - ramp(0.26, 0.36, p))),
                    child: Column(
                      children: [
                        const _Kicker('주차장', light: true),
                        const SizedBox(height: 14),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: _gradientTitle('내 차가 서 있던 ', '그 자리', size: narrow ? 36 : 64, color: venomInkColor),
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          '주차장 CCTV 영상에서 내 차 주변에 일어난 일을 찾아 드립니다.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 15, height: 1.7, color: venomInkSubColor),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              // 시점이 옮겨 가며 어두운 화면으로 넘어간다. 내 차는 이 위에 남는다
              // (사건 표시·꼬리표는 그 전에 걷히므로 이 아래에 있어도 된다)
              if (dark > 0)
                Positioned.fill(
                  child: IgnorePointer(
                    child: ColoredBox(color: venomNightColor.withValues(alpha: dark)),
                  ),
                ),
              // 내 차
              Positioned(
                left: carX - carW / 2,
                top: carY - carW / _carAspect / 2,
                width: carW,
                height: carW / _carAspect,
                child: IgnorePointer(
                  child: Opacity(
                    opacity: ramp(0.24, 0.27, p),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        // 바닥 그림자
                        Positioned(
                          left: carW * (0.32 - 0.24 * side),
                          right: carW * (0.32 - 0.24 * side),
                          bottom: carW * 0.01,
                          height: carW * 0.06,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(carW),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.30 * bgIn),
                                  blurRadius: carW * 0.05,
                                  spreadRadius: carW * 0.01,
                                ),
                              ],
                            ),
                          ),
                        ),
                        Positioned.fill(child: TurntableCar(angle: carAngle)),
                      ],
                    ),
                  ),
                ),
              ),
              // 차량 충돌: 빠져나가는 차 (내 차 앞을 지나므로 내 차 위에 그린다)
              if (lot > 0 && leaverT < 1)
                car(
                  x: leaver(leaverT).at.dx,
                  y: leaver(leaverT).at.dy + rise,
                  width: parkedW * leaver(leaverT).scale,
                  angle: leaver(leaverT).angle,
                  grey: true,
                ),
              // 직접 파손의 사람과 낯선 물체(축구공)
              if (s3 > 0 && gone(2) > 0)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _LotActorsPainter(
                        fade: gone(2),
                        personH: personH,
                        kicker: (feet: Offset(kickerX, feetY), show: ramp(0, 0.25, s3), leg: leg),
                      ),
                    ),
                  ),
                ),
              if (s4 > 0 && gone(3) > 0)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _LotActorsPainter(
                        fade: gone(3),
                        personH: personH,
                        ball: (center: ball, radius: ballSize, turn: -roll * math.pi * 4),
                      ),
                    ),
                  ),
                ),
              // 부딪힌 자리마다 점 → 선
              for (var i = 0; i < events.length; i++)
                if (dotOf(i) > 0)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: HitMarkPainter(
                          hit: events[i].hit,
                          anchor: events[i].anchor,
                          dot: dotOf(i),
                          line: lineOf(i),
                          color: venomAccentColor,
                        ),
                      ),
                    ),
                  ),
              // 꼬리표 글. 넓은 화면은 선 끝에, 좁은 화면은 아래쪽에 차례로 쌓는다
              if (narrow)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: _StopButtons.space,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 10,
                    children: [
                      for (var i = 0; i < events.length; i++)
                        if (labelOf(i) > 0) label(i),
                    ],
                  ),
                )
              else
                for (var i = 0; i < events.length; i++)
                  if (labelOf(i) > 0)
                    Positioned(
                      left: (events[i].right ? events[i].anchor.dx + 12 : events[i].anchor.dx - 282).clamp(
                        8.0,
                        math.max(8.0, w - 278),
                      ),
                      top: events[i].anchor.dy - 16,
                      width: 270,
                      child: label(i),
                    ),
            ],
          ),
        );
      },
    );
  }
}

typedef _Door = ({double hinge, double top, double bottom, double reach, double open});

/// 주차장 사건 속 사람·문·축구공. 3D 차 그림과 어울리게 회색 톤의 납작한 그림으로 그린다.
class _LotActorsPainter extends CustomPainter {
  _LotActorsPainter({required this.fade, required this.personH, this.door, this.rider, this.kicker, this.ball});

  final double fade;
  final double personH;

  /// 문콕 차의 오른쪽 문. [_Door.open] 0→1로 바깥 모서리가 [_Door.reach]만큼 벌어진다.
  final _Door? door;

  /// 문으로 내리는 사람.
  final ({Offset feet, double show})? rider;

  /// 발로 차는 사람. [leg]는 차는 다리의 각도(라디안, π/2가 똑바로 아래, π가 왼쪽).
  final ({Offset feet, double show, double leg})? kicker;
  final ({Offset center, double radius, double turn})? ball;

  static const _ink = Color(0xFF55516A);

  @override
  void paint(Canvas canvas, Size size) {
    if (rider case final r? when r.show > 0) _person(canvas, r.feet, r.show);
    if (door case final d? when d.open > 0) _door(canvas, d);
    if (kicker case final k? when k.show > 0) _person(canvas, k.feet, k.show, kickLeg: k.leg);
    if (ball case final b?) _ball(canvas, b.center, b.radius, b.turn);
  }

  void _person(Canvas canvas, Offset feet, double show, {double? kickLeg}) {
    final h = personH;
    final color = _ink.withValues(alpha: show * fade);
    final limb = Paint()
      ..color = color
      ..strokeWidth = h * 0.075
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final hip = feet - Offset(0, h * 0.45);
    final neck = feet - Offset(0, h * 0.78);
    // 다리
    if (kickLeg == null) {
      canvas.drawLine(hip, feet - Offset(h * 0.05, 0), limb);
      canvas.drawLine(hip, feet + Offset(h * 0.05, 0), limb);
    } else {
      canvas.drawLine(hip, feet + Offset(h * 0.04, 0), limb);
      canvas.drawLine(hip, hip + Offset(math.cos(kickLeg), math.sin(kickLeg)) * h * 0.45, limb);
    }
    // 몸통 · 팔 · 머리
    canvas.drawLine(
      neck,
      hip,
      Paint()
        ..color = color
        ..strokeWidth = h * 0.17
        ..strokeCap = StrokeCap.round,
    );
    final shoulder = neck + Offset(0, h * 0.04);
    final swing = kickLeg == null ? 0.0 : h * 0.06; // 찰 때 팔을 벌린다
    canvas.drawLine(shoulder, Offset(neck.dx - h * 0.13 - swing, hip.dy - h * 0.06), limb);
    canvas.drawLine(shoulder, Offset(neck.dx + h * 0.13 + swing, hip.dy - h * 0.06), limb);
    canvas.drawCircle(feet - Offset(0, h * 0.9), h * 0.09, Paint()..color = color);
  }

  void _door(Canvas canvas, _Door d) {
    final x1 = d.hinge + d.reach * d.open;
    // 문은 앞쪽(보는 쪽)으로 열리므로 바깥 모서리가 조금 더 크게 보인다
    final panel = Path()
      ..moveTo(d.hinge, d.top)
      ..lineTo(x1, d.top - 3 * d.open)
      ..lineTo(x1, d.bottom + 4 * d.open)
      ..lineTo(d.hinge, d.bottom)
      ..close();
    canvas.drawPath(panel, Paint()..color = const Color(0xFFBDBCC3).withValues(alpha: fade));
    final glass = Path()
      ..moveTo(d.hinge, d.top)
      ..lineTo(x1, d.top - 3 * d.open)
      ..lineTo(x1, d.top + (d.bottom - d.top) * 0.4)
      ..lineTo(d.hinge, d.top + (d.bottom - d.top) * 0.4)
      ..close();
    canvas.drawPath(glass, Paint()..color = const Color(0xFF6E6D76).withValues(alpha: 0.7 * fade));
    canvas.drawPath(
      panel,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0xFF8F8E96).withValues(alpha: fade),
    );
  }

  /// 흰 바탕에 검은 오각형 무늬 축구공. [turn]만큼 굴러 무늬가 돈다.
  void _ball(Canvas canvas, Offset c, double r, double turn) {
    canvas.drawOval(
      Rect.fromCenter(center: c + Offset(0, r * 0.95), width: r * 1.8, height: r * 0.4),
      Paint()..color = Colors.black.withValues(alpha: 0.15 * fade),
    );
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(turn);
    final circle = Rect.fromCircle(center: Offset.zero, radius: r);
    canvas.drawOval(circle, Paint()..color = Colors.white.withValues(alpha: fade));
    canvas.clipPath(Path()..addOval(circle));
    final patch = Paint()..color = const Color(0xFF2A2833).withValues(alpha: fade);
    Path pentagon(Offset at, double radius, double spin) => Path()
      ..addPolygon([
        for (var i = 0; i < 5; i++)
          at + Offset(math.cos(spin + i * math.pi * 2 / 5), math.sin(spin + i * math.pi * 2 / 5)) * radius,
      ], true);
    canvas.drawPath(pentagon(Offset.zero, r * 0.36, -math.pi / 2), patch);
    for (var i = 0; i < 5; i++) {
      final a = -math.pi / 2 + math.pi / 5 + i * math.pi * 2 / 5;
      canvas.drawPath(pentagon(Offset(math.cos(a), math.sin(a)) * r * 0.95, r * 0.3, a), patch);
    }
    canvas.restore();
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1, r * 0.06)
        ..color = const Color(0xFF9E9CA8).withValues(alpha: fade),
    );
  }

  @override
  bool shouldRepaint(_LotActorsPainter old) => true;
}

/// 검은 3D 차를 옅은 회색 차로 (밝기를 올리고 대비를 줄인다. 투명도는 그대로).
const _greyCar = ColorFilter.matrix([
  0.45, 0, 0, 0, 120, //
  0, 0.45, 0, 0, 120, //
  0, 0, 0.45, 0, 126, //
  0, 0, 0, 1, 0, //
]);

/// 첫 화면 배경: 천천히 움직이는 사진 + 왼쪽·위아래 어둡게 + 빛망울 (design_pic).
class _PhotoBackdrop extends StatelessWidget {
  const _PhotoBackdrop();

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      const ClipRect(child: DriftingPhoto()),
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              Colors.black.withValues(alpha: 0.78),
              Colors.black.withValues(alpha: 0.35),
              Colors.black.withValues(alpha: 0.15),
            ],
            stops: const [0, 0.5, 1],
          ),
        ),
      ),
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.black.withValues(alpha: 0.45), Colors.transparent, Colors.black.withValues(alpha: 0.5)],
            stops: const [0, 0.3, 1],
          ),
        ),
      ),
      RepaintBoundary(
        child: IgnorePointer(
          child: Ambient(
            period: const Duration(seconds: 40),
            builder: (_, t, _) => CustomPaint(painter: BokehPainter(t)),
          ),
        ),
      ),
    ],
  );
}

// ───────────────────────── 2. 어두운 정지 장면 ─────────────────────────

const List<_CalloutData> _stillMarks = [
  (icon: Icons.directions_car_rounded, title: '내 차량', text: '노란색으로 표시된 내 차를 누릅니다.'),
  (icon: Icons.crop_free_rounded, title: '파손 부위', text: '빨간 모서리로 파손된 곳을 표시합니다.'),
  (icon: Icons.grid_on_rounded, title: '차량 네모칸', text: '네 점으로 차가 딱 들어오는 네모칸을 표시합니다.'),
  (icon: Icons.swap_horiz_rounded, title: '파손 상황', text: '파손 부위가 CCTV를 향한 면인지, 그 건너편 면인지 고를 수 있습니다.'),
];

class _StillScene extends StatelessWidget {
  const _StillScene({required this.admin});

  final bool admin;

  static const length = 3.0; // 창 높이의 몇 배 동안 붙어 있는지

  @override
  Widget build(BuildContext context) => StickyScene(
    length: length,
    waitPinned: true,
    builder: (context, p, view) {
      final w = view.width;
      final h = view.height;
      final narrow = w < 900;
      // 앞 장면에서 넘겨받은 내 차(오른쪽을 본 옆모습)가 어두운 화면 가운데에서 CCTV 장면 속 자리로 옮겨 가고,
      // 제목 "피해 차량을 직접 표시"가 뜬 뒤 CCTV 장면 상자가 차를 둘러싸며 뜬다. 이어서 표시 넷이 꼬리표와 켜진다
      final move = Curves.easeInOut.transform(ramp(0.0, 0.16, p));
      final titleIn = ramp(0.12, 0.24, p);
      final enter = ramp(0.18, 0.30, p); // CCTV 장면 상자
      // 넓은 화면은 제목을 왼쪽에 그대로 두고 꼬리표만 붙는다. 좁은 화면은 자리가 없어 제목이 걷힌 뒤 꼬리표가 붙는다
      final titleOut = narrow ? ramp(0.28, 0.34, p) : 0.0;
      final marks = [for (var i = 0; i < 4; i++) ramp(0.32 + 0.12 * i, 0.42 + 0.12 * i, p)]; // 마지막은 0.78에 다 켜진다
      final roomy = w >= 1250;
      final room = _frameRoom(context, view);

      // 상자 크기는 넘겨받은 차 크기에 맞춘다: 차가 줄지 않고 그대로 상자 속 자리에 들어가게.
      // 차 자리(myCar)는 상자 폭의 53%, 옆모습 차는 그 자리 폭의 97%를 채운다 (_stillCar)
      final hand = _InputsScene.handOffCar(context, view);
      final carFrame = hand.width * 0.95 / 0.97 / StillFramePainter.myCar.width;
      // 상자 높이는 차가 위아래로 움직이지 않게 맞춘다: 상자 속 차 자리가 넘겨받은 차 높이에 오도록.
      // 상자가 상단 바나 아래 버튼에 걸리면 그만큼만 옮긴다
      Rect place(double cx, double fw) {
        final fh = fw * 0.62;
        final carH = fw * StillFramePainter.myCar.width * 0.97 / 0.95 / TurntableCar.aspect;
        final carMid = StillFramePainter.myCar.top + StillFramePainter.myCar.height / 2;
        final double top = (hand.center.dy - carH * 0.055 - fh * carMid).clamp(
          topBarHeight(context) + 8,
          math.max(topBarHeight(context) + 8, h - _StopButtons.space - fh),
        );
        return Rect.fromLTWH(cx - fw / 2, top, fw, fh);
      }

      final fw = math.min(carFrame, room.fw);
      final frame = place(narrow ? w / 2 : (roomy ? w - 368 - fw / 2 : w * 0.70), fw);
      // 넓은 창은 제목을 상자와 세로 가운데에 맞춘다 (제목·설명 덩어리 높이 약 280).
      // 덜 넓은 창은 왼쪽 꼬리표를 제목 아래에 쌓아야 하므로 제목을 위쪽에 둔다
      final titleTop = narrow
          ? topBarHeight(context) + 16
          : room.beside
          ? math.max(topBarHeight(context) + 24, frame.center.dy - 140)
          : math.max(topBarHeight(context) + 24, h * 0.2);
      // 왼쪽 꼬리표: 자리가 넉넉하면 제목 오른쪽(상자 왼편)에, 아니면 제목 아래에 둔다
      final belowTitle = math.min(titleTop + 310, h - _StopButtons.space - 170);
      Offset inFrame(Offset f) => Offset(frame.left + frame.width * f.dx, frame.top + frame.height * f.dy);
      final t = StillFramePainter.targets;

      return Stack(
        children: [
          const Positioned.fill(child: ColoredBox(color: venomNightColor)),
          // 제목
          Positioned(
            left: narrow ? 16 : 56,
            width: narrow ? w - 32 : w * 0.42,
            top: titleTop,
            child: Opacity(
              opacity: titleIn * (1 - titleOut),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _Kicker('비식별화된 CCTV 첫 장면'),
                  const SizedBox(height: 16),
                  Text.rich(
                    TextSpan(
                      children: [
                        const TextSpan(text: '피해 차량을\n'),
                        TextSpan(
                          text: '직접 표시',
                          style: TextStyle(
                            foreground: Paint()
                              ..shader = const LinearGradient(colors: [venomAccentLightColor, venomAccentPinkColor])
                                  .createShader(const Rect.fromLTWH(0, 0, 300, 60)),
                          ),
                        ),
                      ],
                    ),
                    style: TextStyle(
                      fontSize: narrow ? 40 : 72,
                      fontWeight: FontWeight.w600,
                      height: 1.15,
                      letterSpacing: -1.5,
                    ),
                  ),
                  const SizedBox(height: 18),
                  _sentences(const [
                    '피해자가 차량에 직접 값을 입력합니다.',
                    '그 표시를 기준으로 분석하여 찾습니다.',
                  ], const TextStyle(fontSize: 15, height: 1.7, color: venomNightSubColor)),
                ],
              ),
            ),
          ),
          // 장면
          Positioned.fromRect(
            rect: frame,
            child: Opacity(
              opacity: enter,
              child: Transform.scale(
                scale: 0.9 + 0.1 * enter,
                child: DecoratedBox(
                  // 장면 뒤 보라 빛
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [
                      BoxShadow(color: venomAccentLightColor.withValues(alpha: 0.30), blurRadius: 60, spreadRadius: 4),
                    ],
                  ),
                  child: RepaintBoundary(
                    child: ExcludeSemantics(
                      child: Ambient(
                        period: const Duration(seconds: 6),
                        builder: (_, at, _) => CustomPaint(
                          painter: StillFramePainter(marks: marks, glow: enter, t: at),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // 3D 차: 앞 장면에서 넘겨받은 자리에서 장면 속 내 차 자리로 옮겨 간다
          _stillCar(frame, move, hand),
          // 표시는 3D 차 위에 겹친다
          Positioned.fromRect(
            rect: frame,
            child: IgnorePointer(
              child: ExcludeSemantics(
                // 파손 상황은 CCTV 쪽 ↔ 건너편을 2.5초마다 번갈아 고르며 그 면을 칠한다
                child: Ambient(
                  period: const Duration(seconds: 5),
                  builder: (_, at, _) => CustomPaint(
                    painter: StillFramePainter(
                      marks: marks,
                      glow: enter,
                      t: 0,
                      marksOnly: true,
                      side: ramp(0.40, 0.50, at) - ramp(0.90, 1.0, at),
                    ),
                  ),
                ),
              ),
            ),
          ),
          _callouts(
            view: view,
            light: false,
            items: _stillMarks,
            progress: marks,
            // 내 차량 왼쪽 → 파손 부위 오른쪽 → 차량 네모칸 왼쪽 → 파손 상황 오른쪽 (켜지는 차례대로 좌우 번갈아).
            // 왼쪽 꼬리표는 제목·설명 아래에 둔다
            anchors: roomy
                ? [
                    Offset(frame.left - 70, room.beside ? frame.top + frame.height * 0.3 : belowTitle),
                    Offset(frame.right + 70, frame.top + frame.height * 0.78),
                    Offset(frame.left - 70, room.beside ? frame.top + frame.height * 0.72 : belowTitle + 100),
                    Offset(frame.right + 70, frame.top + frame.height * 0.18),
                  ]
                : [for (var i = 0; i < 4; i++) Offset(56 + 282, belowTitle - 20 + 72.0 * i)],
            targets: [inFrame(t[0]), inFrame(t[1]), inFrame(t[2]), inFrame(t[3])],
          ),
        ],
      );
    },
  );

  /// 정지 장면 속 내 차 자리([StillFramePainter.myCar])에 서는 3D 차(오른쪽을 본 옆모습, -90°).
  /// [move] 0→1로 앞 장면이 넘겨준 자리([from])에서 장면 속 자리로 옮겨 가며 크기를 맞춘다.
  /// 옆모습 차 길이가 그 자리 폭에 맞는다.
  /// 상자 폭과 왼쪽 꼬리표 자리. 넓은 창은 제목(56~516) · 왼쪽 꼬리표(352) · 상자 · 오른쪽 꼬리표(368)를
  /// 나란히 두고([beside]), 덜 넓으면 왼쪽 꼬리표를 제목 아래로 내려 상자를 넓힌다.
  static ({double fw, bool beside}) _frameRoom(BuildContext context, Size view) {
    final w = view.width;
    final maxByHeight = (view.height - topBarHeight(context) - _StopButtons.space - 24) / 0.62;
    if (w < 900) return (fw: math.min(w - 32, maxByHeight), beside: false);
    if (w < 1250) return (fw: math.min(w * 0.45, maxByHeight), beside: false);
    final beside = w - 1236 >= 480;
    return (fw: math.min(beside ? w - 1236 : w - 884, maxByHeight), beside: beside);
  }

  /// 상자 속 자리에 서는 차 폭. 주차장 장면은 차를 이 크기로 맞춰 넘겨준다.
  static double carWidthFor(BuildContext context, Size view) =>
      _frameRoom(context, view).fw * StillFramePainter.myCar.width * 0.97 / 0.95;

  Widget _stillCar(Rect frame, double move, ({Offset center, double width}) from) {
    final spot = Rect.fromLTWH(
      frame.left + frame.width * StillFramePainter.myCar.left,
      frame.top + frame.height * StillFramePainter.myCar.top,
      frame.width * StillFramePainter.myCar.width,
      frame.height * StillFramePainter.myCar.height,
    );
    // 프레임 폭: 옆모습 차는 프레임 폭의 약 95%라, 노란 네모 폭의 97%를 채우게
    final toWidth = spot.width * 0.97 / 0.95;
    // 옆모습 차는 프레임 높이의 13%~76% 사이에 그려져 있다: 그 가운데를 노란 네모 가운데에 맞춘다
    final to = Offset(spot.center.dx, spot.center.dy + toWidth / TurntableCar.aspect * 0.055);
    final width = from.width + (toWidth - from.width) * move;
    final center = Offset.lerp(from.center, to, move)!;
    final height = width / TurntableCar.aspect;
    return Positioned(
      left: center.dx - width / 2,
      top: center.dy - height / 2,
      width: width,
      height: height,
      child: const IgnorePointer(child: TurntableCar(angle: -90)),
    );
  }
}

// ───────────────────────── 3. 경찰에 낼 자료 · 법적 안전장치 · 마무리 ─────────────────────────

/// 사이클 제목: 작은 소제목 + 큰 두 줄 제목(둘째 줄 일부에 보라→모브 그라데이션).
Widget _cycleTitle(BuildContext context, {required String kicker, required String first, required String accent}) {
  final narrow = isNarrow(context);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Reveal(child: _Kicker(kicker)),
      const SizedBox(height: 16),
      Reveal(
        delay: const Duration(milliseconds: 100),
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(text: first),
              TextSpan(
                text: accent,
                style: TextStyle(
                  foreground: Paint()
                    ..shader = const LinearGradient(colors: [venomAccentLightColor, venomAccentPinkColor])
                        .createShader(const Rect.fromLTWH(0, 0, 320, 60)),
                ),
              ),
            ],
          ),
          style: TextStyle(fontSize: narrow ? 34 : 52, fontWeight: FontWeight.w600, height: 1.2, letterSpacing: -1.2),
        ),
      ),
    ],
  );
}

/// 경찰에 낼 자료: 왼쪽 설명 셋, 오른쪽 결과 화면의 장면 카드 미리보기.
class _Evidence extends StatelessWidget {
  const _Evidence({required this.admin});

  final bool admin;

  @override
  Widget build(BuildContext context) {
    final items = _evidence(admin: admin);
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _cycleTitle(context, kicker: '경찰에 낼 자료', first: '확인이 끝나면\n', accent: '시간이 남습니다'),
        const SizedBox(height: 36),
        for (final (i, t) in items.indexed)
          Reveal(
            delay: Duration(milliseconds: 200 + 140 * i),
            child: Container(
              margin: const EdgeInsets.only(bottom: 18),
              padding: const EdgeInsets.only(top: 14),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: venomAccentLightColor.withValues(alpha: 0.4))),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  Text(t.title, style: const TextStyle(fontSize: 16, height: 1.5, fontWeight: FontWeight.w600)),
                  _WordWrap(t.text, style: const TextStyle(fontSize: 14, height: 1.7, color: venomNightSubColor)),
                ],
              ),
            ),
          ),
      ],
    );
    const card = Reveal(delay: Duration(milliseconds: 360), dy: 60, child: _ResultPreview());
    if (MediaQuery.sizeOf(context).width < 1000) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [text, const SizedBox(height: 24), card]);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(child: text),
        const SizedBox(width: 64),
        const SizedBox(width: 440, child: card),
      ],
    );
  }
}

/// 결과 화면(07장 2.9)의 장면 카드 모양: 장면 번호 · 고정됨 · "영상 시작부터" 큰 시간 · 추정 실제 시각. 보기용 예시 값이다.
class _ResultPreview extends StatelessWidget {
  const _ResultPreview();

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Container(
      padding: const EdgeInsets.all(20),
      decoration: darkGlass(radius: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                decoration: BoxDecoration(
                  color: picAccentColor.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(pillRadius),
                  border: Border.all(color: picAccentLightColor.withValues(alpha: 0.5)),
                ),
                child: const Text(
                  '장면 01',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: picAccentLightColor),
                ),
              ),
              const Spacer(),
              const Icon(Icons.push_pin_rounded, size: 16, color: venomNightSubColor),
              const SizedBox(width: 4),
              const Text('고정됨', style: TextStyle(fontSize: 12, color: venomNightSubColor)),
            ],
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.25),
              borderRadius: BorderRadius.circular(14),
              border: const Border(left: BorderSide(color: picAccentLightColor, width: 3)),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text('영상 시작부터', style: TextStyle(fontSize: 12, letterSpacing: 0.6, color: venomNightSubColor)),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '01:12:40 ~ 01:13:05',
                    style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                      color: venomNightTextColor,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6,
            children: [
              Padding(
                padding: EdgeInsets.only(top: 2),
                child: Icon(Icons.schedule_rounded, size: 15, color: venomNightSubColor),
              ),
              Expanded(
                child: Text(
                  '2026-10-17 19:41:07 ~ 19:41:32 (관리자 입력 기준 추정)',
                  style: TextStyle(fontSize: 13, height: 1.5, color: venomNightSubColor),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// 법적 안전장치: 아이콘과 함께 넷을 격자로.
class _Safeguards extends StatelessWidget {
  const _Safeguards({required this.admin});

  final bool admin;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _cycleTitle(context, kicker: '법적 안전장치', first: '영상은 ', accent: '합법적으로\n확인합니다'),
      const SizedBox(height: 36),
      _Grid(
        minItemWidth: 220,
        children: [
          for (final (i, g) in _safeguards(admin: admin).indexed)
            Reveal(
              delay: Duration(milliseconds: 200 + 140 * i),
              child: Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  color: Colors.white.withValues(alpha: 0.04),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 10,
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: venomAccentLightColor.withValues(alpha: 0.6)),
                      ),
                      child: Icon(g.icon, size: 18, color: venomAccentLightColor),
                    ),
                    Text(g.title, style: const TextStyle(fontSize: 16, height: 1.5, fontWeight: FontWeight.w600)),
                    _WordWrap(g.text, style: const TextStyle(fontSize: 14, height: 1.7, color: venomNightSubColor)),
                  ],
                ),
              ),
            ),
        ],
      ),
    ],
  );
}

/// 마지막: 보라 그라데이션 카드와 [사건 목록으로] (레퍼런스의 주문 양식 자리).
class _Finale extends StatelessWidget {
  const _Finale();

  static const _finaleColor = Color(0xFFB48AD6);

  @override
  Widget build(BuildContext context) => Reveal(
    child: Container(
      padding: EdgeInsets.all(isNarrow(context) ? 28 : 48),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        // "알아 두세요" 글자색(venomAccentLightColor)보다 조금 진한 연보라 한 가지. 글자는 어두운 색으로 (대비 약 7:1)
        color: _finaleColor,
        boxShadow: [
          BoxShadow(color: _finaleColor.withValues(alpha: 0.35), blurRadius: 60, offset: const Offset(0, 20)),
        ],
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 24,
        runSpacing: 20,
        children: [
          const Text(
            '이제 사건을 확인해 보세요',
            style: TextStyle(fontSize: 28, fontWeight: FontWeight.w600, color: venomNightColor, letterSpacing: -0.6),
          ),
          FilledButton(
            onPressed: () => context.go('/videos'),
            style: FilledButton.styleFrom(
              // 화면 바탕(venomNightColor)보다 보랏빛이 조금 더 돌고 조금 밝은 남보라. 흰 글자와 약 13:1
              backgroundColor: const Color(0xFF2F2A4D),
              foregroundColor: Colors.white,
              minimumSize: const Size(0, 48),
              padding: const EdgeInsets.symmetric(horizontal: 24),
            ),
            child: const Text('사건 목록으로'),
          ),
        ],
      ),
    ),
  );
}

/// 폭에 맞춰 칸 수를 정하는 격자. 칸 하나가 [minItemWidth]보다 좁아지면 줄을 바꾼다.
/// 한 줄의 칸은 높이를 맞춘다(가장 큰 칸 기준).
class _Grid extends StatelessWidget {
  const _Grid({required this.minItemWidth, required this.children});

  final double minItemWidth;
  final List<Widget> children;

  static const _gap = 16.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final columns = math.max(
        1,
        math.min(children.length, ((constraints.maxWidth + _gap) / (minItemWidth + _gap)).floor()),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: _gap,
        children: [
          for (var start = 0; start < children.length; start += columns)
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: _gap,
                children: [
                  for (var i = start; i < start + columns; i++)
                    Expanded(child: i < children.length ? children[i] : const SizedBox.shrink()),
                ],
              ),
            ),
        ],
      );
    },
  );
}
