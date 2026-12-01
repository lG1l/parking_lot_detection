import 'dart:math' as math;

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
  (title: '영상 업로드', text: '위탁계약에 동의하고 CCTV 영상을 올립니다. 피해자가 초대를 수락하기 전에도 올릴 수 있습니다.', note: '업로드가 끝나면 영상 상태 화면으로'),
  (title: '진행도 확인', text: '[사건 목록]에서 영상을 눌러 진행도를 봅니다. 피해자가 차량과 파손 부위를 입력하면 분석이 시작됩니다.', note: "입력 전에는 '입력 대기 중'"),
  (
    title: '후보 확인',
    text: '분석이 끝나면 관리·감독 안내에 동의한 뒤, 피해자와 함께 후보 영상을 확인하고 찾은 장면을 [찾음]으로 고정합니다.',
    note: '열람은 관리·감독 동의 후에만 가능',
  ),
  (title: '결과 확인', text: '확인을 끝내면 결과 화면에서 고정한 장면의 원본 영상 기준 시간을 봅니다.', note: '원본 기준 시간과 추정 실제 시각'),
];

const List<_Step> _victimSteps = [
  (title: '초대 수락', text: '[채팅]에서 관리자의 사건 초대를 [수락]합니다.', note: '수락해야 사건이 목록에 보입니다'),
  (title: '진행도 확인', text: '[사건 목록]에서 영상을 눌러 진행도를 봅니다.', note: "준비되면 '사전 입력 필요'"),
  (title: '차량·파손 입력', text: '영상이 준비되면 내 차량과 파손 부위를 입력합니다.', note: '빨간 모서리로 파손 부위 표시'),
  (title: '후보 확인', text: '분석이 끝나면 관리자 화면에서 관리자와 함께 후보 영상을 확인합니다.', note: '후보 영상은 관리자 화면에서'),
  (title: '시간 확인', text: '확인이 끝나면 [사건 목록]에서 고정한 사건 지점의 시간을 다시 볼 수 있습니다. 경찰에 신고할 때 전달하세요.', note: '열람기한까지 다시 볼 수 있습니다'),
];

typedef _Tip = ({String title, String text});

const List<_Tip> _adminFeatures = [
  (title: '개인정보 마스킹', text: '사람 얼굴과 번호판이 가려진 장면만 분석에 사용합니다.'),
  (title: '후보 구간 선별', text: '차량 이동과 파손 입력을 바탕으로 점수가 매겨진 후보를 보여 줍니다.'),
  (title: '관리자 최종 확인', text: '후보는 관리자가 하나씩 확인하고 결과를 저장합니다.'),
];

// 피해자 화면은 관리자 일 대신 피해자가 하는 일과 받는 것을 쓴다 (D-306)
const List<_Tip> _victimFeatures = [
  (title: '개인정보 마스킹', text: '사람 얼굴과 번호판이 가려진 장면만 분석에 사용합니다.'),
  (title: '후보 구간 선별', text: '내가 입력한 차량과 파손 부위를 바탕으로 점수가 매겨진 후보를 고릅니다.'),
  (title: '사건 지점 시간', text: '관리자와 함께 찾은 장면의 시간을 [사건 목록]에서 다시 볼 수 있습니다.'),
];

const List<_Tip> _adminTips = [
  (title: '관리·감독 안내', text: '후보 화면에 들어갈 때마다 동의 후 열람합니다.'),
  (title: '열람 기한', text: '기한이 지나면 영상과 후보를 다시 볼 수 없습니다.'),
  (title: '피해자 계정', text: '목록만 볼 수 있고 후보·결과 화면은 열리지 않습니다.'),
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

class _InfoBody extends StatelessWidget {
  const _InfoBody({required this.admin});

  final bool admin;

  @override
  Widget build(BuildContext context) {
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
  const _Kicker(this.text, {this.light = false});

  final String text;
  final bool light; // 밝은 바탕 위

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.8,
      color: light ? venomAccentColor : venomAccentLightColor,
    ),
  );
}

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
            spacing: 3,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: light ? venomInkColor : venomNightTextColor,
                ),
              ),
              Text(
                text,
                style: TextStyle(fontSize: 12.5, height: 1.5, color: light ? venomInkSubColor : venomNightSubColor),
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
            left: anchors[i].dx < targets[i].dx ? anchors[i].dx - 240 : anchors[i].dx + 12,
            top: anchors[i].dy - 16,
            width: 228,
            child: Opacity(
              opacity: progress[i],
              child: _Callout(icon: c.icon, title: c.title, text: c.text, light: light),
            ),
          ),
      ],
    ),
  );
}

// ───────────────────────── 1. 밝은 첫 화면: 입력값 ─────────────────────────

typedef _InputTile = ({String label, IconData icon, Color top, Color bottom});

/// 사용자가 넣는 입력값 다섯 가지 (레퍼런스의 병). 가운데가 [CCTV 영상].
const List<_InputTile> _inputs = [
  (label: '녹화 시각', icon: Icons.schedule_rounded, top: Color(0xFF7FA6F2), bottom: Color(0xFF3550B0)),
  (label: '사건 연결', icon: Icons.link_rounded, top: Color(0xFFF0B07A), bottom: Color(0xFFA85A23)),
  (label: 'CCTV 영상', icon: Icons.videocam_rounded, top: Color(0xFFC889B5), bottom: Color(0xFF6B3A7E)),
  (label: '내 차량', icon: Icons.directions_car_rounded, top: Color(0xFF79CDA8), bottom: Color(0xFF1F7A5C)),
  (label: '파손 부위', icon: Icons.crop_free_rounded, top: Color(0xFFAE97EA), bottom: Color(0xFF5A3FA8)),
];

const _featureIcons = [Icons.blur_on_rounded, Icons.filter_alt_rounded, Icons.verified_user_rounded];

class _InputsScene extends StatelessWidget {
  const _InputsScene({required this.admin});

  final bool admin;

  @override
  Widget build(BuildContext context) {
    final features = admin ? _adminFeatures : _victimFeatures;
    return StickyScene(
      length: 2.8,
      builder: (context, p, view) {
        final w = view.width;
        final h = view.height;
        final narrow = w < 900;
        final gather = ramp(0.10, 0.32, p); // 제목이 걷히고 가운데 타일만 남는다
        final drop = ramp(0.82, 1.0, p); // 가운데 타일이 기울며 떨어진다
        final dark = ramp(0.88, 1.0, p);
        final callout = [
          for (var i = 0; i < 3; i++) ramp(0.36 + 0.12 * i, 0.48 + 0.12 * i, p) * (1 - ramp(0.80, 0.88, p)),
        ];

        final base = narrow ? 60.0 : 100.0;
        final spacing = math.min(w * (narrow ? 0.19 : 0.16), 210.0);
        final centerScale = 1.25 + (narrow ? 0.35 : 0.75) * gather;
        final cx = w / 2;
        final cy = (h * 0.68) + ((narrow ? h * 0.36 : h * 0.52) - h * 0.68) * gather + h * 0.75 * drop;
        final half = base * centerScale / 2;

        return ClipRect(
          child: Stack(
            children: [
              // 살구·라벤더 바탕과 천천히 떠도는 빛
              Positioned.fill(
                child: Ambient(
                  period: const Duration(seconds: 16),
                  builder: (_, t, _) => DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: Alignment(-0.6 + 0.3 * math.sin(math.pi * 2 * t), -0.8),
                        radius: 1.4,
                        colors: const [venomLilacColor, Colors.white, venomPeachColor],
                        stops: const [0, 0.5, 1],
                      ),
                    ),
                  ),
                ),
              ),
              // 제목
              Positioned(
                left: 16,
                right: 16,
                top: h * (narrow ? 0.13 : 0.15),
                child: Opacity(
                  opacity: 1 - gather,
                  child: Transform.translate(
                    offset: Offset(0, -60 * gather),
                    child: Column(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(pillRadius),
                            color: Colors.white.withValues(alpha: 0.7),
                            border: Border.all(color: venomAccentColor.withValues(alpha: 0.2)),
                          ),
                          child: _Kicker(admin ? '주차장 관리자 안내' : '사건 관계자 안내', light: true),
                        ),
                        const SizedBox(height: 22),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: _gradientTitle('놓친 순간을 ', '다시 찾다', size: narrow ? 44 : 84, color: venomInkColor),
                        ),
                        const SizedBox(height: 18),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: Text(
                            admin
                                ? '주차장 CCTV 영상의 개인정보를 가린 뒤 물피도주 후보 구간을 선별합니다. 최종 판단은 관리자가 합니다.'
                                : '주차장 CCTV 영상의 개인정보를 가린 뒤 물피도주 후보 구간을 선별합니다. 후보 영상은 관리자와 함께 확인합니다.',
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 15, height: 1.7, color: venomInkSubColor),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              // 입력값 타일
              Positioned.fill(
                child: Ambient(
                  period: const Duration(seconds: 5),
                  builder: (_, t, _) => Stack(
                    children: [
                      for (final (i, tile) in _inputs.indexed)
                        if (i != 2)
                          _placeTile(
                            tile: tile,
                            center: Offset(
                              cx + (i - 2) * spacing * (1 + 0.9 * gather),
                              h * 0.68 + 7 * math.sin(math.pi * 2 * (t + i * 0.2)),
                            ),
                            size: base,
                            opacity: 1 - gather,
                            showLabel: true,
                          )
                        else
                          _placeTile(
                            tile: tile,
                            center: Offset(cx, cy + 7 * math.sin(math.pi * 2 * (t + 0.4)) * (1 - gather)),
                            size: base * centerScale,
                            opacity: 1 - dark,
                            angle: 0.7 * drop,
                            showLabel: gather < 0.5,
                          ),
                    ],
                  ),
                ),
              ),
              _callouts(
                view: view,
                light: true,
                items: [for (final (i, f) in features.indexed) (icon: _featureIcons[i], title: f.title, text: f.text)],
                progress: callout,
                anchors: [
                  Offset(cx - half - 90, cy - half * 0.9),
                  Offset(cx + half + 90, cy),
                  Offset(cx - half - 90, cy + half * 0.9),
                ],
                targets: [
                  Offset(cx - half * 0.7, cy - half * 0.45),
                  Offset(cx + half * 0.8, cy),
                  Offset(cx - half * 0.7, cy + half * 0.5),
                ],
              ),
              // 아래 안내
              Positioned(
                left: 0,
                right: 0,
                bottom: 28,
                child: Opacity(
                  opacity: 1 - gather,
                  child: const Text(
                    '스크롤해서 살펴보기',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, letterSpacing: 1, color: venomInkSubColor),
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

  Widget _placeTile({
    required _InputTile tile,
    required Offset center,
    required double size,
    required double opacity,
    required bool showLabel,
    double angle = 0,
  }) => Positioned(
    left: center.dx - size / 2,
    top: center.dy - size / 2,
    width: size,
    height: size + 36,
    child: Opacity(
      opacity: opacity.clamp(0.0, 1.0),
      child: Column(
        children: [
          Transform.rotate(
            angle: angle,
            child: _GlossyTile(tile: tile, size: size),
          ),
          const SizedBox(height: 12),
          AnimatedOpacity(
            opacity: showLabel ? 1 : 0,
            duration: const Duration(milliseconds: 200),
            child: Text(
              tile.label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.visible,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: venomInkColor),
            ),
          ),
        ],
      ),
    ),
  );
}

/// 광택 있는 입력값 타일 (레퍼런스의 유리병 느낌을 2D로).
class _GlossyTile extends StatelessWidget {
  const _GlossyTile({required this.tile, required this.size});

  final _InputTile tile;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: Stack(
      children: [
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(size * 0.28),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [tile.top, tile.bottom],
              ),
              boxShadow: [
                BoxShadow(
                  color: tile.bottom.withValues(alpha: 0.45),
                  blurRadius: size * 0.35,
                  offset: Offset(0, size * 0.18),
                ),
              ],
            ),
          ),
        ),
        // 위쪽 광택
        Positioned(
          left: size * 0.08,
          right: size * 0.08,
          top: size * 0.05,
          height: size * 0.42,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(size * 0.24),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.white.withValues(alpha: 0.45), Colors.white.withValues(alpha: 0)],
              ),
            ),
          ),
        ),
        Center(
          child: Icon(tile.icon, size: size * 0.42, color: Colors.white),
        ),
      ],
    ),
  );
}

// ───────────────────────── 2. 어두운 정지 장면 ─────────────────────────

const List<_CalloutData> _stillMarks = [
  (icon: Icons.directions_car_rounded, title: '내 차량', text: '정지 장면에서 내 차를 누르면 노란 테두리가 생깁니다.'),
  (icon: Icons.crop_free_rounded, title: '파손 부위', text: '빨간 모서리로 파손된 곳을 표시합니다.'),
  (icon: Icons.grid_on_rounded, title: '바닥 모서리', text: '네 점으로 차가 선 바닥을 잡습니다.'),
  (icon: Icons.blur_on_rounded, title: '가려진 번호판', text: '얼굴과 번호판은 가린 채로만 보입니다.'),
];

class _StillScene extends StatelessWidget {
  const _StillScene({required this.admin});

  final bool admin;

  @override
  Widget build(BuildContext context) => StickyScene(
    length: 2.6,
    builder: (context, p, view) {
      final w = view.width;
      final h = view.height;
      final narrow = w < 900;
      final enter = ramp(0.0, 0.12, p);
      final move = ramp(0.26, 0.42, p); // 제목이 걷히고 장면이 가운데로
      final marks = [for (var i = 0; i < 4; i++) ramp(0.46 + 0.1 * i, 0.56 + 0.1 * i, p)];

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
            width: narrow ? w - 32 : w * 0.34,
            top: narrow ? topBarHeight(context) + 16 : h * 0.36,
            child: Opacity(
              opacity: enter * (1 - move),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _Kicker('정지 장면'),
                  const SizedBox(height: 16),
                  Text.rich(
                    TextSpan(
                      children: [
                        const TextSpan(text: '한 장면에\n'),
                        TextSpan(
                          text: '정확히 표시',
                          style: TextStyle(
                            foreground: Paint()
                              ..shader = const LinearGradient(colors: [venomAccentLightColor, venomAccentPinkColor])
                                  .createShader(const Rect.fromLTWH(0, 0, 300, 60)),
                          ),
                        ),
                      ],
                    ),
                    style: TextStyle(
                      fontSize: narrow ? 34 : 56,
                      fontWeight: FontWeight.w600,
                      height: 1.15,
                      letterSpacing: -1.5,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    admin ? '피해자가 정지 장면에서 차량과 파손 부위를 표시하면 분석이 시작됩니다.' : '영상이 준비되면 정지 장면에서 내 차량과 파손 부위를 표시합니다.',
                    style: const TextStyle(fontSize: 15, height: 1.7, color: venomNightSubColor),
                  ),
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
              delay: Duration(milliseconds: 120 * i),
              child: Container(
                constraints: const BoxConstraints(minHeight: 250),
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
                    Text(s.text, style: const TextStyle(fontSize: 14, height: 1.7, color: venomNightSubColor)),
                    const Spacer(),
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.only(top: 12),
                      decoration: BoxDecoration(
                        border: Border(top: BorderSide(color: Colors.white.withValues(alpha: 0.10))),
                      ),
                      child: Text(s.note, style: const TextStyle(fontSize: 12, color: venomAccentLightColor)),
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
                    Text(t.text, style: const TextStyle(fontSize: 14, height: 1.7, color: venomNightSubColor)),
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

  @override
  Widget build(BuildContext context) => Reveal(
    child: Container(
      padding: EdgeInsets.all(isNarrow(context) ? 28 : 48),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        gradient: const LinearGradient(colors: [venomAccentColor, venomAccentPinkColor]),
        boxShadow: [
          BoxShadow(color: venomAccentColor.withValues(alpha: 0.4), blurRadius: 60, offset: const Offset(0, 20)),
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
            style: TextStyle(fontSize: 28, fontWeight: FontWeight.w600, color: Colors.white, letterSpacing: -0.6),
          ),
          FilledButton(
            onPressed: () => context.go('/videos'),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: venomAccentColor,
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
