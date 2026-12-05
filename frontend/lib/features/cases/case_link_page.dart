import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/api/api.dart';
import '../../core/session.dart';
import '../../core/widgets/common.dart';
import '../info/info_motion.dart' show Ambient, BracketPainter, darkGlass, ramp, reduceMotion;

/// 피해자 아이디가 없거나 피해자 계정이 아닐 때 (07장 2.3, 05장 21번).
const inviteeInvalidMessage = '피해자 계정을 찾을 수 없습니다. 아이디를 다시 확인해 주세요.';

/// 사건 이름을 비웠을 때 (캔버스 2.3, D-237).
const caseNameEmptyMessage = '사건 이름을 입력해 주세요.';

/// 사건 이름 최대 글자 수 (D-237 초안). 목록 한 칸에 들어가는 길이로 정했다.
const caseNameMaxLength = 50;

/// 관리자 계정이 아니면 목록으로 보낸다. 서버도 403 `ROLE_NOT_ALLOWED`로 막는다 (D-204).
void requireAdmin(BuildContext context, WidgetRef ref) {
  ref
      .read(meProvider.future)
      .then(
        (me) {
          if (!me.isAdmin && context.mounted) redirectTo(context, '/videos');
        },
        onError: (Object e) {
          if (context.mounted) handleCommonError(context, e);
        },
      );
}

/// 2.3 사건 관계자 연결 (관리자). 사건 이름과 피해자 아이디를 넣고 [연결]하면 24번으로 가린 이름을 확인하는 창을 띄우고(D-206),
/// 창에서 [연결]하면 수락 대기 사건이 생기고(21번) 그 사건의 업로드 화면으로 간다 (D-204, D-233).
class CaseLinkPage extends ConsumerStatefulWidget {
  const CaseLinkPage({super.key});

  @override
  ConsumerState<CaseLinkPage> createState() => _CaseLinkPageState();
}

class _CaseLinkPageState extends ConsumerState<CaseLinkPage> {
  final _name = TextEditingController();
  final _victim = TextEditingController();
  bool _busy = false;
  String? _nameError;
  String? _error;

  @override
  void initState() {
    super.initState();
    requireAdmin(context, ref);
  }

  @override
  void dispose() {
    _name.dispose();
    _victim.dispose();
    super.dispose();
  }

  Future<void> _link() async {
    final name = _name.text.trim();
    final id = _victim.text.trim();
    if (name.isEmpty || id.isEmpty) {
      setState(() {
        _nameError = name.isEmpty ? caseNameEmptyMessage : null;
        _error = id.isEmpty ? '피해자 아이디를 입력하세요' : null;
      });
      return;
    }
    setState(() {
      _busy = true; // 같은 피해자를 두 번 누르면 사건이 둘 생기므로 바로 막는다
      _nameError = null;
      _error = null;
    });
    final api = ref.read(apiProvider);
    try {
      // 아이디 오타로 무관한 계정에 정지 장면이 보이지 않게, 가린 이름으로 한 번 더 확인한다 (D-206)
      final found = await api.lookupInvitee(id); // 24
      if (!mounted) return;
      final ok = await confirm(
        context,
        '${found.loginId} (${found.maskedName}) 님을 연결합니다.',
        content: Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: '${found.loginId} (${found.maskedName})',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: pointColor),
              ),
              const TextSpan(text: ' 님을 연결합니다.'),
            ],
          ),
          textAlign: TextAlign.center,
        ),
        title: '피해자 계정을 연결할까요?',
        okLabel: '연결',
      );
      if (!ok || !mounted) return;
      // 백엔드 연결 필요: 21번 사건 생성·피해자 연결
      await backendNotice(context, ref, '연결');
      final created = await api.createCase(found.loginId, caseName: name); // 21
      refreshSession(ref);
      if (mounted) redirectTo(context, '/cases/${created.id}/upload');
    } catch (e) {
      if (!mounted) return;
      if (errorCode(e) == 'INVITEE_INVALID') {
        setState(() => _error = inviteeInvalidMessage);
      } else {
        handleCommonError(context, e);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PageFrame(
      current: NavItem.link,
      title: '사건 관계자 연결',
      titleStrong: '연결',
      // 왼쪽 입력, 오른쪽 화면 절반 크기의 움직이는 흐름 카드 (이용 안내 첫 화면의 유리판처럼). 좁으면 아래로 쌓는다
      child: LayoutBuilder(
        builder: (context, box) {
          // design_car: 왼쪽 입력도 오른쪽 흐름 카드와 같은 높이의 유리 카드로 둔다
          final form = DarkGlass(
            radius: 24,
            tint: 0.05,
            padding: const EdgeInsets.fromLTRB(32, 30, 32, 30),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  spacing: 14,
                  children: [
                    const DialogBadge(Icons.link_rounded, color: pointColor),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 4,
                        children: [
                          WordText(
                            '새 사건 만들기',
                            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: inkColor),
                          ),
                          WordText('사건 이름과 피해자 아이디를 적어 주세요.', style: TextStyle(fontSize: 14, color: subColor)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 28),
                _GlassField(
                  label: '사건 이름',
                  icon: Icons.folder_open_rounded,
                  hint: '예: 지하 2층 B-14 문콕',
                  controller: _name,
                  enabled: !_busy,
                  maxLength: caseNameMaxLength,
                  error: _nameError,
                  onChanged: () {
                    if (_nameError != null) setState(() => _nameError = null);
                  },
                  onSubmitted: _link,
                ),
                const SizedBox(height: 18),
                _GlassField(
                  label: '피해자 아이디',
                  icon: Icons.alternate_email_rounded,
                  hint: '피해자가 가입한 아이디',
                  controller: _victim,
                  enabled: !_busy,
                  error: _error,
                  onChanged: () {
                    if (_error != null) setState(() => _error = null);
                  },
                  onSubmitted: _link,
                ),
                const SizedBox(height: 22),
                // 안내: 분홍 띠를 두른 작은 상자
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: const Color(0x0FFFFFFF),
                    border: const Border(left: BorderSide(color: focusLineColor, width: 3)),
                  ),
                  child: const Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 10,
                    children: [
                      Padding(
                        padding: EdgeInsets.only(top: 2),
                        child: Icon(Icons.info_outline_rounded, size: 18, color: pointColor),
                      ),
                      Expanded(
                        child: WordText(
                          '피해자 계정을 연결하면 사건이 생성되고, 피해자가 [채팅]에서 수락 시 최종 연결됩니다.\nCCTV 영상 업로드는 바로 진행할 수 있습니다.',
                          style: TextStyle(fontSize: 14, height: 1.7, color: subColor),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 26),
                SizedBox(
                  height: 52,
                  child: FilledButton.icon(
                    onPressed: _busy ? null : _link,
                    style: FilledButton.styleFrom(shape: const StadiumBorder()),
                    icon: _busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.link_rounded, size: 20),
                    label: const WordText('연결', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          );
          if (isNarrow(context)) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [form, const SizedBox(height: 32), const _LinkFlowPanel()],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: RiseIn(child: form)),
              const SizedBox(width: 28),
              const Expanded(
                child: RiseIn(delay: Duration(milliseconds: 90), child: _LinkFlowPanel()),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// design_car: 위에 작은 이름, 아래 아이콘이 달린 둥근 유리 입력칸. 포커스면 분홍 테두리, 에러면 빨간 테두리와 글.
class _GlassField extends StatefulWidget {
  const _GlassField({
    required this.label,
    required this.icon,
    required this.controller,
    required this.enabled,
    required this.onChanged,
    required this.onSubmitted,
    this.hint,
    this.error,
    this.maxLength,
  });

  final String label;
  final IconData icon;
  final String? hint;
  final TextEditingController controller;
  final bool enabled;
  final String? error;
  final int? maxLength;
  final VoidCallback onChanged;
  final VoidCallback onSubmitted;

  @override
  State<_GlassField> createState() => _GlassFieldState();
}

class _GlassFieldState extends State<_GlassField> {
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _focus.dispose();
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
          padding: const EdgeInsets.symmetric(horizontal: 16),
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
                  enabled: widget.enabled,
                  maxLength: widget.maxLength,
                  style: const TextStyle(fontSize: 16, color: inkColor),
                  decoration: InputDecoration(
                    hintText: widget.hint,
                    counterText: '',
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    filled: false,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                  onChanged: (_) => widget.onChanged(),
                  onSubmitted: (_) => widget.onSubmitted(),
                ),
              ),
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
          ),
      ],
    );
  }
}

/// 오른쪽 흐름 카드: 큰 카드 한 장에 한 단계씩 보인다. 연결 요청 → 위탁계약 → 영상 업로드 순서로
/// 카드가 오른쪽에서 들어와 그림이 움직이며 그 행동을 보여 주고, 왼쪽으로 빠지며 다음 카드가 들어온다.
/// "동작 줄이기"가 켜져 있으면 세 카드를 움직임 없이 다 끝난 그림으로 차례로 쌓아 보인다.
class _LinkFlowPanel extends StatelessWidget {
  const _LinkFlowPanel();

  /// 카드 한 장이 머무는 시간.
  static const _perCard = Duration(milliseconds: 8000);
  static const _cardHeight = 500.0;

  static final _cards = <_FlowCard>[
    (title: '연결 요청', art: (q) => _ConnectArt(q)),
    (title: '위탁계약', art: (q) => _ContractArt(q)),
    (title: '영상 업로드', art: (q) => _UploadArt(q)),
  ];

  @override
  Widget build(BuildContext context) {
    if (reduceMotion(context)) {
      return Column(
        spacing: 16,
        children: [for (var i = 0; i < _cards.length; i++) SizedBox(height: _cardHeight, child: _card(i, 1))],
      );
    }
    return SizedBox(
      height: _cardHeight,
      child: Ambient(
        period: _perCard * _cards.length,
        builder: (context, t, _) {
          final pos = t * _cards.length;
          final index = pos.floor().clamp(0, _cards.length - 1);
          final q = pos - index; // 이 카드 안 진행도 0→1
          // 들어옴 0~0.1 · 나감 0.9~1
          final enter = Curves.easeOutCubic.transform(ramp(0, 0.1, q));
          final leave = Curves.easeInCubic.transform(ramp(0.9, 1, q));
          final card = _card(index, q);
          return Opacity(
            opacity: enter * (1 - leave),
            child: Transform.translate(
              offset: Offset(70 * (1 - enter) - 70 * leave, 0),
              child: leave < 0.01
                  ? card
                  : ImageFiltered(
                      imageFilter: ImageFilter.blur(sigmaX: 8 * leave, sigmaY: 8 * leave),
                      child: card,
                    ),
            ),
          );
        },
      ),
    );
  }

  /// [i]번째 카드. [q]는 그림 진행도.
  Widget _card(int i, double q) {
    final c = _cards[i];
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: ColoredBox(
        color: const Color(0xFF16141A).withValues(alpha: 0.35),
        child: Container(
          padding: const EdgeInsets.fromLTRB(26, 24, 26, 22),
          decoration: darkGlass(radius: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  WordText(
                    (i + 1).toString().padLeft(2, '0'),
                    style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w300, color: picAccentLightColor),
                  ),
                  const SizedBox(width: 12),
                  WordText(
                    c.title,
                    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: picTextColor),
                  ),
                  const Spacer(),
                  WordText('${i + 1} / ${_cards.length}', style: const TextStyle(fontSize: 13, color: picSubColor)),
                ],
              ),
              const SizedBox(height: 18),
              // 그림 자리
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0x14FFFFFF), Color(0x05FFFFFF)],
                    ),
                    border: Border.all(color: picLineColor),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: c.art(q),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

typedef _FlowCard = ({String title, Widget Function(double q) art});

/// 그림 속 작은 유리 상자.
BoxDecoration _miniGlass({double radius = 14, Color? border}) => BoxDecoration(
  borderRadius: BorderRadius.circular(radius),
  color: const Color(0xFF1C1A22).withValues(alpha: 0.85),
  border: Border.all(color: border ?? picLineColor),
  boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.35), blurRadius: 24, offset: const Offset(0, 10))],
);

/// 위에서 살짝 내려앉으며 나타난다 ([v] 0→1).
Widget _popIn(double v, Widget child, {double dy = 14}) => Opacity(
  opacity: v.clamp(0.0, 1.0),
  child: Transform.translate(offset: Offset(0, dy * (1 - v)), child: child),
);

/// 1. 연결 요청: 사건 이름·피해자 아이디가 쳐지고 [연결]이 눌린 뒤,
///    관리자와 피해자 사이에 점선이 이어지고 [수락 대기 중]이 붙는다.
class _ConnectArt extends StatelessWidget {
  const _ConnectArt(this.q);

  final double q;

  static const _name = 'B2 기둥 옆 긁힘';
  static const _id = 'victim02';

  @override
  Widget build(BuildContext context) {
    final typedName = _name.substring(0, (_name.length * ramp(0.06, 0.22, q)).round());
    final typedId = _id.substring(0, (_id.length * ramp(0.24, 0.36, q)).round());
    final press = ramp(0.38, 0.42, q) * (1 - ramp(0.42, 0.46, q)); // 버튼이 눌렸다 올라옴
    final formOut = ramp(0.46, 0.56, q);
    final linkIn = ramp(0.5, 0.6, q);
    final line = ramp(0.58, 0.74, q);
    final chip = ramp(0.76, 0.84, q);
    final cursorOn = (q * 12).floor().isEven;
    Widget field(String label, String value, bool typing) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        WordText(label, style: const TextStyle(fontSize: 11, color: picSubColor)),
        Container(
          height: 30,
          alignment: Alignment.centerLeft,
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: Color(0x40FFFFFF), width: 1.5)),
          ),
          child: WordText(
            '$value${typing && cursorOn ? '|' : ''}',
            style: const TextStyle(fontSize: 15, color: picTextColor),
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        final h = box.maxHeight;
        final form = Opacity(
          opacity: 1 - formOut,
          child: Transform.translate(
            offset: Offset(0, -20 * formOut),
            child: Center(
              child: Container(
                width: math.min(300, w - 48),
                padding: const EdgeInsets.all(20),
                decoration: _miniGlass(),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 14,
                  children: [
                    field('사건 이름', typedName, q < 0.23),
                    field('피해자 아이디', typedId, q >= 0.23 && q < 0.38),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Transform.scale(
                        scale: 1 - 0.08 * press,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                          decoration: BoxDecoration(
                            color: Color.lerp(picAccentColor, const Color(0xFF8E1C5E), press),
                            borderRadius: BorderRadius.circular(pillRadius),
                          ),
                          child: const WordText(
                            '연결',
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        // 관리자 ── 점선 ── 피해자
        final left = Offset(w * 0.22, h * 0.45);
        final right = Offset(w * 0.78, h * 0.45);
        Widget person(Offset at, IconData icon, String label, {bool pulse = false}) {
          final ring = pulse ? (math.sin(q * math.pi * 10) * 0.5 + 0.5) * chip : 0.0;
          return Positioned(
            left: at.dx - 40,
            top: at.dy - 40,
            width: 80,
            child: _popIn(
              linkIn,
              Column(
                spacing: 8,
                children: [
                  Container(
                    width: 80,
                    height: 80,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: const Color(0xFF231F2B),
                      border: Border.all(color: Color.lerp(picLineColor, picAccentLightColor, ring)!, width: 2),
                      boxShadow: [
                        BoxShadow(
                          color: picAccentColor.withValues(alpha: 0.35 * ring),
                          blurRadius: 24,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    child: Icon(icon, size: 36, color: picTextColor),
                  ),
                  WordText(label, style: const TextStyle(fontSize: 12, color: picSubColor)),
                ],
              ),
            ),
          );
        }

        return Stack(
          children: [
            if (formOut < 1) Positioned.fill(child: form),
            if (linkIn > 0) ...[
              Positioned.fill(
                child: CustomPaint(
                  painter: _DashLinePainter(
                    from: left + const Offset(44, 0),
                    to: right - const Offset(44, 0),
                    progress: line,
                  ),
                ),
              ),
              person(left, Icons.local_parking_rounded, '관리자'),
              person(right, Icons.person_rounded, 'victim02', pulse: true),
              // 가운데 고리 아이콘
              Positioned(
                left: w / 2 - 20,
                top: h * 0.45 - 20,
                child: Transform.scale(
                  scale: Curves.easeOutBack.transform(ramp(0.7, 0.78, q)),
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: const BoxDecoration(shape: BoxShape.circle, color: picAccentColor),
                    child: const Icon(Icons.link_rounded, size: 22, color: Colors.white),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: h * 0.45 + 70,
                child: Center(
                  child: _popIn(
                    chip,
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(pillRadius),
                        border: Border.all(color: picLineColor),
                      ),
                      child: const Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: '사건 생성  ·  ',
                              style: TextStyle(color: picSubColor),
                            ),
                            TextSpan(
                              text: '수락 대기 중',
                              style: TextStyle(color: picAccentLightColor, fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                        style: TextStyle(fontSize: 13),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// [from]에서 [to]로 [progress]만큼 점선을 긋는다.
class _DashLinePainter extends CustomPainter {
  _DashLinePainter({required this.from, required this.to, required this.progress});

  final Offset from;
  final Offset to;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0) return;
    final paint = Paint()
      ..color = picAccentLightColor
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    final total = (to - from).distance * progress;
    final dir = (to - from) / (to - from).distance;
    for (double d = 0; d < total; d += 12) {
      canvas.drawLine(from + dir * d, from + dir * math.min(d + 6, total), paint);
    }
  }

  @override
  bool shouldRepaint(_DashLinePainter old) => old.progress != progress || old.from != from || old.to != to;
}

/// 2. 위탁계약: 계약서 줄이 차례로 나타나고 읽는 선이 내려간 뒤, 동의 칸에 체크가 그려지고
///    [동의 기록 저장] 도장이 찍힌다.
class _ContractArt extends StatelessWidget {
  const _ContractArt(this.q);

  final double q;

  @override
  Widget build(BuildContext context) {
    final docIn = Curves.easeOutCubic.transform(ramp(0.02, 0.12, q));
    final read = ramp(0.14, 0.5, q); // 읽는 선
    final box = ramp(0.5, 0.56, q);
    final tick = ramp(0.58, 0.68, q);
    final stamp = ramp(0.74, 0.8, q);
    const lines = [0.92, 0.78, 0.86, 0.6, 0.9, 0.7, 0.82, 0.5];
    // 그림 자리가 작으면 계약서를 통째로 줄여 넣는다
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: _popIn(
            docIn,
            dy: 30,
            SizedBox(
              width: 260,
              height: 300,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
                    decoration: _miniGlass(radius: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          spacing: 8,
                          children: [
                            Icon(Icons.description_rounded, size: 18, color: picAccentLightColor),
                            WordText(
                              '개인정보 처리위탁 계약',
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: picTextColor),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        // 계약서 줄: 위에서부터 차례로 나타나고, 읽는 선이 지나간 줄은 밝아진다
                        for (final (i, f) in lines.indexed)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 9),
                            child: FractionallySizedBox(
                              widthFactor: f * ramp(0.04 + i * 0.012, 0.1 + i * 0.012, q),
                              child: Container(
                                height: 6,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(3),
                                  color: Colors.white.withValues(alpha: read * lines.length > i ? 0.32 : 0.12),
                                ),
                              ),
                            ),
                          ),
                        const Spacer(),
                        _popIn(
                          box,
                          Row(
                            spacing: 10,
                            children: [
                              Container(
                                width: 22,
                                height: 22,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(6),
                                  color: tick > 0 ? picAccentColor : Colors.transparent,
                                  border: Border.all(color: tick > 0 ? picAccentColor : picSubColor, width: 1.5),
                                ),
                                child: CustomPaint(painter: _TickPainter(tick)),
                              ),
                              const WordText('위 내용에 동의합니다', style: TextStyle(fontSize: 13, color: picTextColor)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  // 읽는 선
                  if (read > 0 && read < 1)
                    Positioned(
                      left: 14,
                      right: 14,
                      top: 52 + read * 136,
                      child: Container(
                        height: 2,
                        decoration: BoxDecoration(
                          color: picAccentLightColor.withValues(alpha: 0.8),
                          boxShadow: [BoxShadow(color: picAccentLightColor.withValues(alpha: 0.6), blurRadius: 10)],
                        ),
                      ),
                    ),
                  // 도장
                  if (stamp > 0)
                    Positioned(
                      right: -26,
                      bottom: 46,
                      child: Opacity(
                        opacity: stamp,
                        child: Transform.rotate(
                          angle: -0.18,
                          child: Transform.scale(
                            scale: 1.6 - 0.6 * Curves.easeOutBack.transform(stamp),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: picAccentLightColor, width: 2),
                                color: const Color(0xFF1C1A22),
                              ),
                              child: const WordText(
                                '동의 기록 저장',
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: picAccentLightColor),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 체크 표시를 [progress]만큼 그린다.
class _TickPainter extends CustomPainter {
  _TickPainter(this.progress);

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0) return;
    final a = Offset(size.width * 0.24, size.height * 0.52);
    final b = Offset(size.width * 0.43, size.height * 0.7);
    final c = Offset(size.width * 0.78, size.height * 0.3);
    final paint = Paint()
      ..color = Colors.white
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final first = (progress / 0.4).clamp(0.0, 1.0);
    final second = ((progress - 0.4) / 0.6).clamp(0.0, 1.0);
    final path = Path()..moveTo(a.dx, a.dy);
    path.lineTo(a.dx + (b.dx - a.dx) * first, a.dy + (b.dy - a.dy) * first);
    if (second > 0) path.lineTo(b.dx + (c.dx - b.dx) * second, b.dy + (c.dy - b.dy) * second);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_TickPainter old) => old.progress != progress;
}

/// 3. 영상 업로드: 영상 파일이 위에서 내려와 올리기 상자에 들어가고, 진행 막대가 차오른 뒤
///    [업로드 완료]와 함께 영상 화면에서 분석(탐지 상자)이 시작된다.
class _UploadArt extends StatelessWidget {
  const _UploadArt(this.q);

  final double q;

  @override
  Widget build(BuildContext context) {
    final drop = Curves.easeInOutCubic.transform(ramp(0.04, 0.26, q));
    final zoneGlow = ramp(0.2, 0.28, q) * (1 - ramp(0.3, 0.36, q));
    final upload = ramp(0.3, 0.66, q);
    final doneIn = ramp(0.66, 0.72, q);
    final analyze = ramp(0.72, 0.8, q);
    final scan = (q - 0.78).clamp(0.0, 1.0) / 0.12;
    return LayoutBuilder(
      builder: (context, box) {
        final w = math.min(320.0, box.maxWidth - 48);
        final h = box.maxHeight;
        return Stack(
          alignment: Alignment.topCenter,
          children: [
            // 올리기 상자
            Positioned(
              top: h * 0.32,
              width: w,
              child: Opacity(
                opacity: 1 - analyze,
                child: CustomPaint(
                  painter: _DashedBoxPainter(color: Color.lerp(picLineColor, picAccentLightColor, zoneGlow + doneIn)!),
                  child: Container(
                    height: 150,
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    alignment: Alignment.center,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      spacing: 10,
                      children: [
                        Icon(
                          doneIn > 0.5 ? Icons.cloud_done_rounded : Icons.cloud_upload_rounded,
                          size: 34,
                          color: Color.lerp(picSubColor, picAccentLightColor, math.max(zoneGlow, doneIn)),
                        ),
                        if (upload > 0) ...[
                          Row(
                            children: [
                              const WordText('CH01.mp4', style: TextStyle(fontSize: 12, color: picTextColor)),
                              const Spacer(),
                              WordText(
                                doneIn > 0 ? '업로드 완료' : '${(upload * 100).round()}%',
                                style: TextStyle(fontSize: 12, color: doneIn > 0 ? picAccentLightColor : picSubColor),
                              ),
                            ],
                          ),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: SizedBox(
                              height: 5,
                              child: Stack(
                                children: [
                                  const Positioned.fill(child: ColoredBox(color: picLineColor)),
                                  FractionallySizedBox(
                                    widthFactor: upload,
                                    child: const ColoredBox(color: picAccentLightColor),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // 떨어지는 영상 파일
            if (drop < 1)
              Positioned(
                top: -60 + (h * 0.32 + 40) * drop,
                child: Opacity(
                  opacity: 1 - ramp(0.85, 1, drop),
                  child: Transform.rotate(
                    angle: -0.12 * (1 - drop),
                    child: Container(
                      width: 120,
                      padding: const EdgeInsets.all(12),
                      decoration: _miniGlass(radius: 12, border: picAccentLightColor.withValues(alpha: 0.6)),
                      child: const Column(
                        spacing: 6,
                        children: [
                          Icon(Icons.movie_rounded, size: 30, color: picAccentLightColor),
                          WordText('CH01.mp4', style: TextStyle(fontSize: 12, color: picTextColor)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            // 분석 시작: 영상 화면 위를 훑는 선과 탐지 상자
            if (analyze > 0)
              Positioned(
                top: h * 0.2,
                width: w,
                child: _popIn(
                  analyze,
                  Column(
                    spacing: 12,
                    children: [
                      Container(
                        height: 170,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          gradient: const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Color(0xFF2A2430), Color(0xFF15131A)],
                          ),
                          border: Border.all(color: picLineColor),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Stack(
                          children: [
                            // 주차 칸 선
                            for (var k = 1; k < 4; k++)
                              Positioned(
                                left: w * k / 4,
                                top: 60,
                                bottom: 0,
                                child: Container(width: 2, color: const Color(0x66FACC15)),
                              ),
                            // 탐지 상자
                            Positioned(
                              left: w * 0.3,
                              top: 78,
                              width: w * 0.3,
                              height: 60,
                              child: Opacity(
                                opacity: ramp(0.35, 0.6, scan),
                                child: CustomPaint(painter: BracketPainter(picAccentLightColor)),
                              ),
                            ),
                            // 훑는 선
                            if (scan < 1)
                              Positioned(
                                left: 0,
                                right: 0,
                                top: 170 * scan.clamp(0.0, 1.0),
                                child: Container(
                                  height: 2,
                                  decoration: BoxDecoration(
                                    color: picAccentLightColor,
                                    boxShadow: [
                                      BoxShadow(color: picAccentLightColor.withValues(alpha: 0.7), blurRadius: 12),
                                    ],
                                  ),
                                ),
                              ),
                            const Positioned(
                              left: 10,
                              top: 8,
                              child: WordText('CH01.mp4', style: TextStyle(fontSize: 11, color: picSubColor)),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                        decoration: BoxDecoration(
                          color: picAccentColor,
                          borderRadius: BorderRadius.circular(pillRadius),
                        ),
                        child: const WordText(
                          '분석 시작',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 점선 둥근 상자 테두리 (올리기 상자).
class _DashedBoxPainter extends CustomPainter {
  _DashedBoxPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    final path = Path()..addRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(14)));
    for (final metric in path.computeMetrics()) {
      for (double d = 0; d < metric.length; d += 10) {
        canvas.drawPath(metric.extractPath(d, math.min(d + 5, metric.length)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBoxPainter old) => old.color != color;
}
