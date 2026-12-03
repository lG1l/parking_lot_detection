import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/session.dart';
import '../../core/widgets/common.dart';
import '../../core/models/account.dart';
import '../auth/signup_rules.dart';
import 'info_motion.dart';

/// 사용법 한 단계: 카드 제목 · 설명 · 아래 한 줄 메모.
typedef _Step = ({String title, String text, String note});

// 사용법 문구의 원본은 07장 2.13이다. 화면 흐름이 바뀌면 함께 고친다 (D-235).
const List<_Step> _adminSteps = [
  (title: '사건 연결', text: '[사건 관계자 연결]에서 피해자 계정 아이디를 입력해 사건에 초대합니다.', note: "수락 전에는 목록에 '수락 대기 중'"),
  (
    title: '영상 업로드',
    text: '위탁계약에 동의하고 CCTV 영상을 올립니다. 영상의 실제 시각을 입력하면 사고 난 시각을 정확히 확인할 수 있습니다.',
    note: '업로드가 끝나면 영상 상태 화면으로',
  ),
  (title: '진행도 확인', text: '[사건 목록]에서 진행도를 확인할 수 있습니다. 피해자가 파손 부위를 입력하면 분석이 시작됩니다.', note: "입력 전에는 '입력 대기 중'"),
  (title: '후보 확인', text: '관리·감독 하에 피해자와 사건 후보를 확인 및 고정합니다.', note: '열람은 관리·감독 동의 후에만 가능'),
  (title: '결과 확인', text: '결과 화면에서 고정된 장면의 시간을 확인할 수 있습니다.', note: '원본 기준 시간과 추정 실제 시각'),
];

const List<_Step> _victimSteps = [
  (title: '초대 수락', text: '[채팅]에서 관리자의 사건 초대를 [수락]합니다.', note: '수락해야 사건이 목록에 보입니다'),
  (title: '진행도 확인', text: '[사건 목록]에서 영상을 눌러 진행도를 봅니다.', note: "준비되면 '사전 입력 필요'"),
  (title: '차량·파손 입력', text: '영상이 준비되면 내 차량과 파손 부위를 입력합니다.', note: '빨간 모서리로 파손 부위 표시'),
  (title: '후보 확인', text: '분석이 끝나면 관리자 화면에서 관리자와 함께 후보 영상을 확인합니다.', note: '후보 영상은 관리자 화면에서'),
  (title: '시간 확인', text: '확인이 끝나면 [사건 목록]에서 고정한 사건 지점의 시간을 다시 볼 수 있습니다. 경찰에 신고할 때 전달하세요.', note: '열람기한까지 다시 볼 수 있습니다'),
];

typedef _Tip = ({String title, String text});

/// 주차장 장면에서 차에 붙는 꼬리표: 서비스가 찾아내는 물피 사건 세 가지 (두 계정 같다).
const List<_Tip> _incidents = [
  (title: '던져진 물체', text: '던지거나 떨어진 물건이 내 차에 닿는 순간을 찾아냅니다.'),
  (title: '문콕', text: '옆 차 문이 열리며 차량에 부딪힌 장면을 찾아 드립니다.'),
  (title: '차량 충돌', text: '움직이는 차가 들이받은 순간을 찾습니다.'),
];

const List<_Tip> _adminTips = [
  (title: '관리·감독 안내', text: '후보 화면에 들어갈 때마다 동의 후 열람합니다.'),
  (title: '열람 기한', text: '기한이 지나면 영상과 후보를 다시 볼 수 없습니다.'),
  (title: '피해자 계정', text: '피해자 계정에서는 시간만 확인 가능합니다. 영상은 관리자 계정에서 확인합니다.'),
];

const List<_Tip> _victimTips = [
  (title: '사건 초대', text: '[채팅]에서 수락해야 그 사건이 목록에 보입니다.'),
  (title: '열람 기한', text: '기한이 지나면 영상과 시간을 다시 볼 수 없습니다.'),
  (title: '후보 확인', text: '후보 영상은 관리자 화면에서 관리자와 함께 봅니다.'),
];

/// 2.13 이용 안내 (두 계정). 로그인 뒤 첫 화면이며 계정에 맞는 사용법만 보인다 (D-235).
/// design_venom 시안: 스크롤에 맞춰 이야기가 넘어간다 (레퍼런스 design_reference/venom.mp4).
/// 1) 밝은 첫 화면: 큰 제목과 떠 있는 입력값 타일 5개 → 가운데 [CCTV 영상]만 남아 기능 꼬리표가 붙고, 기울며 떨어진다.
/// 2) 어두운 정지 장면: 화면에 붙은 채 내 차량 · 파손 부위 · 바닥 모서리 · 가려진 번호판 표시가 꼬리표와 함께 켜진다.
/// 3) 사용 방법 · 안내 · [사건 목록으로]. 3번(`meProvider`)만 부르고 새 API는 없다.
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

class _InfoBody extends StatefulWidget {
  const _InfoBody({required this.admin});

  final bool admin;

  @override
  State<_InfoBody> createState() => _InfoBodyState();
}

class _InfoBodyState extends State<_InfoBody> {
  @override
  Widget build(BuildContext context) {
    final admin = widget.admin;
    final gap = isNarrow(context) ? 96.0 : 140.0;
    return DefaultTextStyle.merge(
      style: const TextStyle(color: venomNightTextColor),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _InputsScene(admin: admin),
          _StillScene(admin: admin),
          SizedBox(height: gap * 0.6),
          _Inner(
            child: _Steps(admin: admin, steps: admin ? _adminSteps : _victimSteps),
          ),
          SizedBox(height: gap),
          _Inner(child: _Tips(tips: admin ? _adminTips : _victimTips)),
          SizedBox(height: gap),
          const _Inner(child: _Finale()),
          const SizedBox(height: 64),
        ],
      ),
    );
  }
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
              Text(
                keepWords(text),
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
      bottom: 40,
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

const _incidentIcons = [Icons.sports_baseball_rounded, Icons.sensor_door_rounded, Icons.car_crash_rounded];

/// 첫 화면부터 주차장까지 한 장면. 스크롤하는 동안 화면에 붙어 있다.
/// 1) 사진 첫 화면 → 왼쪽 글·오른쪽 유리판이 양옆으로 빠지고, 사진이 점점 흐려진다.
/// 2) 살구·라벤더 바탕에 노란 선 주차 칸 5개가 그려지고, 양옆 4칸에는 회색 차가 이미 서 있다.
///    3D 차가 멀리서 작게 나타나 앞을 보도록 돌며 커진 뒤, 가운데 빈 칸에 들어가 선다.
/// 3) design_venom 모션: 주차장이 걷히고 차가 가운데로 떠올라 기능 꼬리표가 붙은 뒤, 빙글 돌며 떨어진다.
class _InputsScene extends StatelessWidget {
  const _InputsScene({required this.admin});

  final bool admin;

  static const _carAspect = TurntableCar.aspect; // 3D 차 프레임 (assets/images/car3d)
  static const _carFrontShare = 0.37; // 프레임 폭에서 앞모습 차가 차지하는 비율
  static const _slots = 5;
  static const _middle = 2; // 내 차가 들어갈 칸
  /// 양옆 칸에 서 있는 회색 차의 기본 방향 (0 앞모습). 칸 기울기만큼 더 돌린다 (slotAngle).
  static const _parkedAngles = [0.0, 0.0, 0.0, 0.0, 0.0];

  @override
  Widget build(BuildContext context) {
    return StickyScene(
      length: 4.2,
      // 멈춤: 첫 화면 · 차가 작게 나타남 · 조금 더 커짐 · 가장 커짐(주차 크기보다 큼)
      //       · 가운데 칸에 주차(차 5대 모두 선명) · 기능 꼬리표 3개가 다 붙음
      // 멈춤: 첫 화면 · 차 나타남(≈62%) · 조금 더 커짐(≈80%, 약 59°) · 거의 앞모습(≈94%, 약 18°) · 가장 커짐(앞모습)
      //       · 칸으로 들어가는 중 · 주차(차 5대 선명)
      //       · 떠오르는 중 · 가운데로 떠오름 · 꼬리표 1 · 꼬리표 2 · 꼬리표 3 · 완전히 오른쪽을 봄 · 오른쪽으로 떠나는 중
      stops: const [0, 0.17, 0.20, 0.27, 0.34, 0.40, 0.47, 0.54, 0.61, 0.70, 0.77, 0.84, 0.90, 0.96],
      builder: (context, p, view) {
        final w = view.width;
        final h = view.height;
        final narrow = w < 900;

        // 1) 첫 화면이 걷히고 사진이 흐려진다
        final exit = ramp(0.02, 0.14, p);
        final blur = ramp(0.08, 0.22, p);
        // 2) 바탕과 주차장이 떠오르고, 차가 멀리서 커지며 다가와 가운데 칸에 선다
        final bgIn = ramp(0.16, 0.30, p);
        final lotIn = ramp(0.20, 0.32, p);
        final grow = Curves.easeOutCubic.transform(ramp(0.16, 0.34, p));
        final land = Curves.easeInOutCubic.transform(ramp(0.34, 0.46, p));
        final titleIn = ramp(0.26, 0.36, p);
        // 3) design_venom 모션: 남은 구간을 0→1로 다시 잰다
        final q = ((p - 0.48) / 0.52).clamp(0.0, 1.0);
        final gather = ramp(0.0, 0.25, q); // 주차장이 걷히고 차가 가운데로
        final drive = Curves.easeInCubic.transform(ramp(0.84, 1.0, q)); // 완전히 오른쪽을 본 모습 그대로 오른쪽으로 달려 나간다
        final dark = ramp(0.86, 1.0, q);
        final callout = [
          for (var i = 0; i < 3; i++) ramp(0.30 + 0.13 * i, 0.43 + 0.13 * i, q) * (1 - ramp(0.80, 0.86, q)),
        ];

        // 주차 칸: 차(앞모습)가 칸 폭의 약 60%만 채워 양옆에 여유가 있게 (실제 주차처럼 차 사이가 떨어져 보인다)
        final base = narrow ? 60.0 : 100.0;
        final parkedW = base * 1.25 * 2.6;
        final slotW = math.min(parkedW * _carFrontShare / 0.55, (w - 24) / _slots);
        final cx = w / 2;
        final groundY = h * (narrow ? 0.70 : 0.74);
        // 칸은 뒤로 갈수록 가운데로 모인다(ParkingLotPainter: 뒤쪽 폭 80%). 차 몸통은 바퀴보다 뒤쪽(화면 위)에 놓이므로
        // 그 높이의 칸 가운데, 즉 앞쪽 기준 위치의 약 88% 지점에 세운다
        Offset slotCenter(int i) => Offset(
          cx + (i - _middle) * slotW * (ParkingLotPainter.narrowing + (1 - ParkingLotPainter.narrowing) * 0.4),
          groundY,
        );
        // 비스듬히 보이는 양옆 칸 방향에 맞춰 차도 돌린다: 가운데에서 한 칸 멀어질 때마다 8°
        double slotAngle(int i) => _parkedAngles[i] - (i - _middle) * 8.0;

        // 내 차: 가장 클 때의 55% 크기로 나타나 → 커지며 앞을 보도록 돌고 → 가운데 칸에 선다 → (venom) 떠오른다 → 떨어진다
        final peakW = narrow ? w * 0.95 : math.min(w * 0.58, 780.0);
        final startW = peakW * 0.55; // 처음부터 너무 작지 않게
        final grownW = startW + (peakW - startW) * grow;
        final grownY = h * 0.50 + h * 0.06 * grow;
        final parkCenterY = groundY - parkedW / _carAspect * 0.46;
        final myParkedW = parkedW * 1.06; // 가운데 내 차는 다른 차보다 아주 조금 크게
        final landedW = grownW + (myParkedW - grownW) * land;
        final landedY = grownY + (parkCenterY - grownY) * land;
        final carW = landedW * (1 + 0.6 * gather);
        final carY = landedY + ((narrow ? h * 0.40 : h * 0.52) - landedY) * gather;
        final carX = cx + (w / 2 + carW) * drive;
        // 차 방향(도, 0이 앞모습): 옆모습으로 다가오며 앞을 보도록 돌고 → 꼬리표 동안 오른쪽을 보도록 돈다
        // 꼬리표가 붙는 동안 -70°까지 돌고(차량 충돌은 이 각도에서), 한 번 더 돌아 완전히 오른쪽(-90°)
        // 앞을 보도록 도는 정도: 크기(grow, 처음에 빠름)와 고른 회전(smoothstep)을 반씩 섞어 회전이 한쪽에 몰리지 않게
        final turn = 0.5 * grow + 0.5 * ramp(0.16, 0.34, p);
        final carAngle = 90 * (1 - turn) - 70 * ramp(0.05, 0.62, q) - 20 * ramp(0.70, 0.80, q);
        final side = math.sin(carAngle * math.pi / 180).abs(); // 옆모습일수록 1
        // 꼬리표 위치는 차가 -70°까지 돈 폭에서 멈춘다: 그 뒤 한 번 더 돌아도(-90°) 글자는 움직이지 않는다
        final calloutSide = math.sin(math.min(carAngle.abs(), 70) * math.pi / 180);
        final half = carW / 2 * (0.4 + 0.55 * calloutSide); // 눈에 보이는 차 반폭 (꼬리표 위치)
        final lot = lotIn * (1 - gather);

        Widget car({
          required double x,
          required double y,
          required double width,
          required double angle,
          Widget Function(Widget)? tint,
        }) {
          final image = TurntableCar(angle: angle);
          return Positioned(
            left: x - width / 2,
            top: y - width / _carAspect / 2,
            width: width,
            height: width / _carAspect,
            child: tint == null ? image : tint(image),
          );
        }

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
              // 살구·라벤더 바탕 (하얗게 뜨지 않게 조금 진하게)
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
                              colors: const [Color(0xFFE6D6EE), Color(0xFFF4ECF4), Color(0xFFF3DDD3)],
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
                        offset: Offset(0, 40 * (1 - lotIn)),
                        child: CustomPaint(
                          painter: ParkingLotPainter(center: Offset(cx, groundY), slotWidth: slotW, slots: _slots),
                        ),
                      ),
                    ),
                  ),
                ),
              // 양옆 4칸에 서 있는 회색 차
              if (lot > 0)
                for (var i = 0; i < _slots; i++)
                  if (i != _middle)
                    car(
                      x: slotCenter(i).dx,
                      y: parkCenterY + 40 * (1 - lotIn),
                      width: parkedW,
                      angle: slotAngle(i),
                      tint: (child) => Opacity(
                        opacity: lot,
                        child: ColorFiltered(colorFilter: _greyCar, child: child),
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
                  opacity: titleIn * (1 - gather),
                  child: Transform.translate(
                    offset: Offset(0, 30 * (1 - titleIn) - 60 * gather),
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
              // 내 차
              Positioned(
                left: carX - carW / 2,
                top: carY - carW / _carAspect / 2,
                width: carW,
                height: carW / _carAspect,
                child: IgnorePointer(
                  child: Opacity(
                    opacity: ramp(0.16, 0.19, p),
                    child: Transform.rotate(
                      angle: 0,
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
                                    color: Colors.black.withValues(alpha: 0.30 * bgIn * (1 - gather)),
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
              ),
              _callouts(
                view: view,
                light: true,
                items: [
                  for (final (i, f) in _incidents.indexed) (icon: _incidentIcons[i], title: f.title, text: f.text),
                ],
                progress: callout,
                // 던져진 물체: 왼쪽 위 → 차 뒤쪽 지붕 · 문콕: 왼쪽 아래 → 차 문 · 차량 충돌: 오른쪽 → 앞 범퍼
                anchors: [
                  Offset(cx - half - 90, carY - half * 0.5),
                  Offset(cx - half - 90, carY + half * 0.5),
                  Offset(cx + half + 90, carY),
                ],
                targets: [
                  Offset(cx - half * 0.72, carY - half * 0.22),
                  Offset(cx - half * 0.30, carY + half * 0.06),
                  Offset(cx + half * 0.86, carY),
                ],
              ),
              // 첫 화면 아래 안내
              Positioned(
                left: 0,
                right: 0,
                bottom: 28,
                child: Opacity(
                  opacity: 1 - exit,
                  child: Text(
                    '스크롤해서 살펴보기',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, letterSpacing: 1, color: picTextColor.withValues(alpha: 0.7)),
                  ),
                ),
              ),
              // 떨어지는 동안 어두운 장면으로 넘어간다
              Positioned.fill(
                child: IgnorePointer(
                  child: ColoredBox(color: venomNightColor.withValues(alpha: dark)),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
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
  (icon: Icons.grid_on_rounded, title: '바닥 모서리', text: '네 점으로 차량의 바닥 모서리를 표시합니다.'),
  (icon: Icons.blur_on_rounded, title: '가려진 번호판', text: '얼굴과 번호판 등 개인정보는 가려집니다.'),
];

class _StillScene extends StatelessWidget {
  const _StillScene({required this.admin});

  final bool admin;

  @override
  Widget build(BuildContext context) => StickyScene(
    length: 3.0,
    // 멈춤: 장면·제목이 나타남 · 장면이 가운데로 커지는 중(차가 들어옴) · 가운데로 커짐 · 차가 자리에 섬
    //       · 표시 1 · 표시 2 · 표시 3 · 표시 4
    stops: const [0.12, 0.28, 0.40, 0.52, 0.62, 0.72, 0.82, 0.92],
    builder: (context, p, view) {
      final w = view.width;
      final h = view.height;
      final narrow = w < 900;
      final enter = ramp(0.0, 0.12, p);
      final move = ramp(0.22, 0.40, p); // 제목이 걷히고 장면이 가운데로 커진다
      final carIn = Curves.easeOutCubic.transform(ramp(0.26, 0.48, p)); // 3D 차가 오른쪽에서 들어온다
      final marks = [for (var i = 0; i < 4; i++) ramp(0.54 + 0.1 * i, 0.62 + 0.1 * i, p)];

      final Rect frame;
      if (narrow) {
        final fw = w - 32;
        frame = Rect.fromCenter(center: Offset(w / 2, h * 0.38), width: fw, height: fw * 0.62);
      } else {
        final fw = math.min(w * 0.42, 600.0) + (math.min(w * 0.5, 720.0) - math.min(w * 0.42, 600.0)) * move;
        final c = Offset.lerp(Offset(w * 0.68, h * 0.55), Offset(w * 0.5, h * 0.55), move)!;
        frame = Rect.fromCenter(center: c, width: fw, height: fw * 0.62);
      }
      Offset inFrame(Offset f) => Offset(frame.left + frame.width * f.dx, frame.top + frame.height * f.dy);
      final t = StillFramePainter.targets;

      return Stack(
        children: [
          const Positioned.fill(child: ColoredBox(color: venomNightColor)),
          // 제목
          Positioned(
            left: narrow ? 16 : 56,
            width: narrow ? w - 32 : w * 0.42,
            top: narrow ? topBarHeight(context) + 16 : h * 0.36,
            child: Opacity(
              opacity: enter * (1 - move),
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
          // 3D 차: 오른쪽 밖에서 왼쪽을 보며 들어와, 장면 속 내 차 자리에 그대로 선다
          if (carIn > 0) _stillCar(frame, w, carIn),
          // 표시는 3D 차 위에 겹친다
          Positioned.fromRect(
            rect: frame,
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: CustomPaint(
                  painter: StillFramePainter(marks: marks, glow: enter, t: 0, marksOnly: true),
                ),
              ),
            ),
          ),
          _callouts(
            view: view,
            light: false,
            items: _stillMarks,
            progress: marks,
            anchors: [
              Offset(frame.left - 70, frame.top + frame.height * 0.22),
              Offset(frame.right + 70, frame.top + frame.height * 0.78),
              Offset(frame.left - 70, frame.top + frame.height * 0.82),
              Offset(frame.right + 70, frame.top + frame.height * 0.24),
            ],
            targets: [inFrame(t[0]), inFrame(t[1]), inFrame(t[2]), inFrame(t[3])],
          ),
        ],
      );
    },
  );

  /// 정지 장면 속 내 차 자리([StillFramePainter.myCar])에 서는 3D 차. [carIn] 0→1로 오른쪽 밖에서 들어와
  /// 왼쪽을 본 옆모습(90°) 그대로 선다. 옆모습 차 길이가 그 자리 폭에 맞는다.
  Widget _stillCar(Rect frame, double screenW, double carIn) {
    final spot = Rect.fromLTWH(
      frame.left + frame.width * StillFramePainter.myCar.left,
      frame.top + frame.height * StillFramePainter.myCar.top,
      frame.width * StillFramePainter.myCar.width,
      frame.height * StillFramePainter.myCar.height,
    );
    // 프레임 폭: 옆모습 차는 프레임 폭의 약 95%라, 노란 네모 폭의 97%를 채우게
    final width = spot.width * 0.97 / 0.95;
    final height = width / TurntableCar.aspect;
    final startX = screenW + width * 0.6;
    final x = startX + (spot.center.dx - startX) * carIn;
    // 옆모습 차는 프레임 높이의 13%~76% 사이에 그려져 있다: 그 가운데를 노란 네모 가운데에 맞춘다
    return Positioned(
      left: x - width / 2,
      top: spot.center.dy - height * 0.445,
      width: width,
      height: height,
      child: const IgnorePointer(child: TurntableCar(angle: 90)),
    );
  }
}

// ───────────────────────── 3. 사용 방법 · 안내 · 마무리 ─────────────────────────

BoxDecoration get _nightCard => BoxDecoration(
  borderRadius: BorderRadius.circular(20),
  color: Colors.white.withValues(alpha: 0.04),
  border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
);

class _Steps extends StatelessWidget {
  const _Steps({required this.admin, required this.steps});

  final bool admin;
  final List<_Step> steps;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Reveal(child: _Kicker(admin ? '관리자 계정 사용법' : '사건 관계자 계정 사용법')),
      const SizedBox(height: 16),
      Reveal(
        delay: const Duration(milliseconds: 100),
        child: Text(
          '${steps.length}단계로 끝나는 사건 처리',
          style: TextStyle(fontSize: isNarrow(context) ? 30 : 44, fontWeight: FontWeight.w600, letterSpacing: -1),
        ),
      ),
      const SizedBox(height: 32),
      _Grid(
        minItemWidth: 200,
        children: [
          for (final (i, s) in steps.indexed)
            Reveal(
              delay: Duration(milliseconds: 200 * i),
              dy: 70,
              replay: true, // 다시 내려올 때마다 차례로 올라온다
              child: Container(
                constraints: const BoxConstraints(minHeight: 220),
                padding: const EdgeInsets.all(24),
                decoration: _nightCard,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      (i + 1).toString().padLeft(2, '0'),
                      style: const TextStyle(
                        fontSize: 44,
                        fontWeight: FontWeight.w300,
                        height: 1,
                        color: venomAccentLightColor,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(s.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 12),
                    Text(
                      keepWords(s.text),
                      style: const TextStyle(fontSize: 14, height: 1.7, color: venomNightSubColor),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ],
  );
}

class _Tips extends StatelessWidget {
  const _Tips({required this.tips});

  final List<_Tip> tips;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Reveal(child: _Kicker('알아 두세요')),
      const SizedBox(height: 28),
      _Grid(
        minItemWidth: 240,
        children: [
          for (final (i, t) in tips.indexed)
            Reveal(
              delay: Duration(milliseconds: 140 * i),
              child: Container(
                padding: const EdgeInsets.only(top: 18),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: venomAccentLightColor.withValues(alpha: 0.5))),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 6,
                  children: [
                    Text(t.title, style: const TextStyle(fontSize: 15, height: 1.6, fontWeight: FontWeight.w600)),
                    Text(
                      keepWords(t.text),
                      style: const TextStyle(fontSize: 14, height: 1.7, color: venomNightSubColor),
                    ),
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
