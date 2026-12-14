import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app/theme.dart';

// design_venom 이용 안내 화면의 움직임 부품 (레퍼런스 design_reference/venom.mp4).
// 스크롤하는 동안 한 장면이 화면에 붙어 있고(StickyScene), 그 안의 물체가 스크롤 진행도에 따라 바뀐다.
// 반복 움직임은 AnimationController로만 돌린다(타이머 없음). "동작 줄이기"가 켜져 있으면 멈춘 그림으로 보인다.

const _tau = math.pi * 2;

bool reduceMotion(BuildContext context) => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

/// [a]~[b] 사이에서 0→1로 부드럽게 오르는 값 (smoothstep).
double ramp(double a, double b, double x) {
  final t = ((x - a) / (b - a)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

/// [period]마다 0→1을 되풀이하는 시간 [t]로 그린다.
class Ambient extends StatefulWidget {
  const Ambient({super.key, required this.period, required this.builder, this.child});

  final Duration period;
  final Widget Function(BuildContext context, double t, Widget? child) builder;
  final Widget? child;

  @override
  State<Ambient> createState() => _AmbientState();
}

class _AmbientState extends State<Ambient> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: widget.period);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (reduceMotion(context)) {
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
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (context, child) => widget.builder(context, _c.value, child),
    child: widget.child,
  );
}

/// 화면에 들어오면 아래에서 떠오르며 한 번 나타난다.
class Reveal extends StatefulWidget {
  const Reveal({super.key, required this.child, this.delay = Duration.zero, this.dy = 32});

  final Widget child;
  final Duration delay;
  final double dy;

  @override
  State<Reveal> createState() => _RevealState();
}

class _RevealState extends State<Reveal> with SingleTickerProviderStateMixin {
  static const _run = Duration(milliseconds: 900);
  late final _c = AnimationController(vsync: this, duration: _run + widget.delay);
  late final Animation<double> _a = CurvedAnimation(
    parent: _c,
    curve: Interval(widget.delay.inMilliseconds / (_run + widget.delay).inMilliseconds, 1, curve: Curves.easeOutCubic),
  );
  Listenable? _scrolls;
  double _viewHeight = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (reduceMotion(context)) {
      _c.value = 1;
      return;
    }
    _viewHeight = MediaQuery.sizeOf(context).height;
    // 장면을 넘기는 바깥 스크롤과, 작은 창에서 쪽 안을 내리는 안쪽 스크롤을 모두 본다
    _scrolls?.removeListener(_check);
    _scrolls = Listenable.merge([
      Scrollable.maybeOf(context)?.position,
      context.findRootAncestorStateOfType<ScrollableState>()?.position,
    ])..addListener(_check);
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  void _check() {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final top = box.localToGlobal(Offset.zero).dy;
    if (_c.status != AnimationStatus.dismissed) return;
    if (top < _viewHeight * 0.92) {
      _c.forward();
      _scrolls?.removeListener(_check);
    }
  }

  @override
  void dispose() {
    _scrolls?.removeListener(_check);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _a,
    builder: (context, child) => Opacity(
      opacity: _a.value,
      child: Transform.translate(offset: Offset(0, (1 - _a.value) * widget.dy), child: child),
    ),
    child: widget.child,
  );
}

/// 창 높이의 [length]배 길이를 스크롤하는 동안 창 하나 크기의 장면이 화면에 붙어 있다.
/// [builder]는 붙어 있는 동안의 진행도 0→1과 창 크기로 장면을 그린다.
///
/// 장면 위치와 [builder]에 넘기는 진행도 모두 스크롤 값(`pixels`)으로 바로 계산한다.
/// 따라가는 지연이 없어서, 휠 한 칸을 굴리면 그만큼 진행한 장면 하나가 그대로 보인다.
class StickyScene extends StatefulWidget {
  const StickyScene({
    super.key,
    required this.length,
    required this.builder,
    this.handOff = false,
    this.waitPinned = false,
  });

  final double length;

  /// 끝나도 위로 밀려 올라가지 않고, 다음 장면이 곧바로 그 자리를 덮는다.
  /// 자리는 창 높이의 `length - 1`배만 차지하고, 붙어 있는 장면은 그 아래로 넘쳐 그린다.
  final bool handOff;

  /// 화면 맨 위에 붙기 전에는 그리지 않는다. 앞 장면이 [handOff]일 때 아래에서 비쳐 보이지 않게 한다.
  final bool waitPinned;
  final Widget Function(BuildContext context, double progress, Size view) builder;

  @override
  State<StickyScene> createState() => _StickySceneState();
}

class _StickySceneState extends State<StickyScene> {
  ScrollPosition? _position;
  double? _contentTop; // 스크롤 내용 안에서 장면 맨 위 위치

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (position != _position) {
      _position?.removeListener(_onScroll);
      _position = position;
      _position?.addListener(_onScroll);
    }
  }

  @override
  void dispose() {
    _position?.removeListener(_onScroll);
    super.dispose();
  }

  /// 그린 뒤 장면이 스크롤 내용 어디에 있는지 잰다. 창 크기·글자 크기가 바뀌면 다시 잰다.
  void _measureTop() {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return;
    final top = viewport.getOffsetToReveal(box, 0).offset;
    if (_contentTop == null || (top - _contentTop!).abs() > 0.5) {
      setState(() => _contentTop = top);
      _onScroll();
    }
  }

  double _target(Size view) {
    final travel = view.height * (widget.length - 1);
    final top = _contentTop;
    final pixels = _position?.hasPixels ?? false ? _position!.pixels : 0.0;
    if (top == null || travel <= 0) return 0;
    return ((pixels - top) / travel).clamp(0.0, 1.0);
  }

  void _onScroll() {
    if (mounted) setState(() {}); // 붙어 있는 위치와 진행도를 이번 프레임에 바로 맞춘다
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureTop());
    final view = MediaQuery.sizeOf(context);
    final drawn = view.height * widget.length; // 장면이 그려지는 길이
    final travel = drawn - view.height;
    final height = widget.handOff ? travel : drawn; // 차지하는 자리
    final pixels = _position?.hasPixels ?? false ? _position!.pixels : 0.0;
    final pinned = _contentTop == null ? 0.0 : (pixels - _contentTop!).clamp(0.0, travel);
    // 장면이 창에서 완전히 벗어나 있으면 그리지 않는다 (안의 반복 움직임도 멈춘다)
    final top = _contentTop == null ? 0.0 : _contentTop! - pixels;
    final offscreen =
        _contentTop != null &&
        (top > view.height * 1.2 ||
            top + drawn < -view.height * 0.2 ||
            (widget.handOff && top + travel < 0) || // 다음 장면이 덮었다
            (widget.waitPinned && top > 0.5));
    return SizedBox(
      height: height,
      child: offscreen
          ? null
          : Stack(
              clipBehavior: widget.handOff ? Clip.none : Clip.hardEdge,
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  top: pinned,
                  height: view.height,
                  child: RepaintBoundary(child: widget.builder(context, _target(view), view)),
                ),
              ],
            ),
    );
  }
}

/// 꼬리표 선: [from]에서 [to]로 [progress]만큼 그리고, 다 그리면 끝에 점을 찍는다.
class CalloutLinesPainter extends CustomPainter {
  CalloutLinesPainter(this.lines, {required this.color});

  final List<({Offset from, Offset to, double progress})> lines;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    for (final l in lines) {
      if (l.progress <= 0) continue;
      final end = Offset.lerp(l.from, l.to, l.progress)!;
      canvas.drawLine(
        l.from,
        end,
        Paint()
          ..color = color.withValues(alpha: 0.55 * l.progress)
          ..strokeWidth = 1,
      );
      if (l.progress > 0.95) {
        canvas.drawCircle(l.to, 6, Paint()..color = color.withValues(alpha: 0.18));
        canvas.drawCircle(l.to, 2.6, Paint()..color = color);
      }
    }
  }

  @override
  bool shouldRepaint(CalloutLinesPainter old) => true;
}

/// 부딪힌 자리 표시: [hit]에 점이 [dot]만큼 커지며 생기고, 그 점에서 [anchor]로 선이 [line]만큼 그어진다.
class HitMarkPainter extends CustomPainter {
  HitMarkPainter({required this.hit, required this.anchor, required this.dot, required this.line, required this.color});

  final Offset hit;
  final Offset anchor;
  final double dot;
  final double line;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (line > 0) {
      canvas.drawLine(
        hit,
        Offset.lerp(hit, anchor, line)!,
        Paint()
          ..color = color.withValues(alpha: 0.55)
          ..strokeWidth = 1,
      );
    }
    final pop = Curves.easeOutBack.transform(dot);
    canvas.drawCircle(hit, 12 * pop, Paint()..color = color.withValues(alpha: 0.18 * dot));
    canvas.drawCircle(hit, 4.5 * pop, Paint()..color = color.withValues(alpha: dot));
  }

  @override
  bool shouldRepaint(HitMarkPainter old) =>
      old.hit != hit || old.anchor != anchor || old.dot != dot || old.line != line || old.color != color;
}

/// 정지 장면 그림. 주차장을 비스듬히 내려다본 CCTV 한 장면 위에 [marks] 네 가지가 차례로 켜진다:
/// 0 고른 차량(노랑) · 1 파손 부위(빨간 모서리) · 2 바닥 네 모서리(파랑) · 3 파손 상황 선택([CCTV 쪽]/[건너편]).
/// 표시 색은 실제 입력 화면과 같다 (theme.dart의 vehicleColor 등).
///
/// 내 차 자리([myCar])는 비워 두고, 화면에서 3D 차를 그 위에 세운다. 그래서 [marksOnly]가 false면 바탕(장면·다른 차·글자)만,
/// true면 표시만 그린다. 바탕 → 3D 차 → 표시 순서로 겹친다.
class StillFramePainter extends CustomPainter {
  StillFramePainter({required this.marks, required this.glow, required this.t, this.marksOnly = false, this.side = 0});

  final List<double> marks;

  /// 파손 상황에서 고른 면: 0 CCTV 쪽(보이는 옆면) → 1 건너편(차 뒤에 가려진 면). 사이 값이면 서서히 바뀐다.
  final double side;

  /// 카메라에 보이는 차 옆면(문 높이 몸통). 차가 오른쪽을 보므로(주차장에서 나온 그대로) 오른쪽이 앞 범퍼다.
  static const nearFace = [
    Offset(0.725, 0.505),
    Offset(0.60, 0.465),
    Offset(0.30, 0.445),
    Offset(0.245, 0.47),
    Offset(0.245, 0.585),
    Offset(0.30, 0.61),
    Offset(0.70, 0.62),
    Offset(0.73, 0.59),
  ];

  /// 건너편 면: 보이는 옆면을 차 폭만큼 뒤(화면 위·조금 오른쪽)로 옮긴 자리. 차에 가려지므로 점선으로 그린다.
  static const farShift = Offset(-0.005, -0.05); // 차 바로 뒤: 지붕선 높이까지만 올라온다
  final double glow;
  final double t; // 반복 시간 (깜빡임·주사선)
  final bool marksOnly;

  /// 3D 차(오른쪽을 본 옆모습, -90°)를 감싸는 노란 네모. 화면은 이 안에 차가 꼭 맞게 세운다 (info_page의 _stillCar).
  static const myCar = Rect.fromLTWH(0.235, 0.37, 0.53, 0.31);

  /// 파손 부위: 뒷문 아래쪽 몸통
  static const damage = Rect.fromLTWH(0.405, 0.50, 0.075, 0.09);

  /// 바닥 네 모서리: 위에서 비스듬히 본 차 밑 바닥 (먼 쪽은 좁고 가까운 쪽은 넓게)
  /// 노란 네모 바로 아래에 붙인다.
  static const floor = [Offset(0.29, 0.655), Offset(0.71, 0.655), Offset(0.77, 0.775), Offset(0.23, 0.775)];

  /// 파손 상황 선택 칩: 장면 오른쪽 위. 입력 화면의 [CCTV 쪽]/[건너편] 중 CCTV 쪽을 고른 모습
  static const situation = Rect.fromLTWH(0.60, 0.13, 0.34, 0.10);

  /// 꼬리표가 가리키는 자리 (장면 안 비율).
  static const targets = [Offset(0.27, 0.48), Offset(0.443, 0.545), Offset(0.25, 0.765), Offset(0.94, 0.18)];

  @override
  void paint(Canvas canvas, Size size) {
    Rect at(Rect f) =>
        Rect.fromLTWH(f.left * size.width, f.top * size.height, f.width * size.width, f.height * size.height);
    Offset pt(Offset f) => Offset(f.dx * size.width, f.dy * size.height);
    final frame = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(20));
    if (marksOnly) {
      canvas.save();
      canvas.clipRRect(frame);
      _marks(canvas, at, pt, size);
      canvas.restore();
      return;
    }

    // 장면 뒤 보라 빛은 info_page에서 BoxShadow로 그린다 (매 프레임 흐림 계산을 피한다)
    canvas.drawRRect(
      frame,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF14132A), Color(0xFF26233F)],
        ).createShader(Offset.zero & size),
    );
    canvas.save();
    canvas.clipRRect(frame);

    // 바닥 원근선
    final line = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..strokeWidth = 1;
    final vanish = Offset(size.width * 0.5, size.height * 0.05);
    for (var i = -3; i <= 9; i++) {
      final bottom = Offset(size.width * (i / 6), size.height);
      final k = (size.height * 0.30 - vanish.dy) / (bottom.dy - vanish.dy);
      canvas.drawLine(Offset.lerp(vanish, bottom, k)!, bottom, line);
    }
    for (final y in [0.36, 0.52, 0.72]) {
      canvas.drawLine(Offset(0, size.height * y), Offset(size.width, size.height * y), line);
    }

    // 주사선과 화면 글자
    final scanY = size.height * ((t * 2) % 1);
    canvas.drawRect(
      Rect.fromLTWH(0, scanY - 30, size.width, 30),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.white.withValues(alpha: 0), Colors.white.withValues(alpha: 0.04)],
        ).createShader(Rect.fromLTWH(0, scanY - 30, size.width, 30)),
    );
    final blink = 0.5 + 0.5 * math.cos(_tau * t * 4);
    canvas.drawCircle(Offset(20, 22), 3.5, Paint()..color = chosenEdgeColor.withValues(alpha: 0.4 + 0.6 * blink));
    _text(canvas, 'CH01   2026-10-17  19:41:07', const Offset(30, 15), Colors.white.withValues(alpha: 0.6));
    canvas.restore();
    canvas.drawRRect(
      frame,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = venomAccentLightColor.withValues(alpha: 0.35),
    );
  }

  /// 표시 네 가지 (3D 차 위에 겹친다).
  void _marks(Canvas canvas, Rect Function(Rect) at, Offset Function(Offset) pt, Size size) {
    // 0 고른 차량: 노란 테두리와 빛
    if (marks[0] > 0) {
      final r = RRect.fromRectAndRadius(at(myCar).inflate(4), Radius.circular(size.width * 0.025));
      canvas.drawRRect(
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6
          ..color = vehicleColor.withValues(alpha: 0.25 * marks[0])
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
      canvas.drawRRect(
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = vehicleColor.withValues(alpha: marks[0]),
      );
    }
    // 1 파손 부위: 주황 바탕 + 빨간 네 모서리
    if (marks[1] > 0) {
      final r = at(damage);
      canvas.drawRect(r, Paint()..color = damageColor.withValues(alpha: 0.30 * marks[1]));
      _brackets(canvas, r, chosenEdgeColor.withValues(alpha: marks[1]));
    }
    // 2 바닥 네 모서리: 파란 점과 연결선
    if (marks[2] > 0) {
      final pts = [for (final f in floor) pt(f)];
      final path = Path()..addPolygon(pts, true);
      canvas.drawPath(path, Paint()..color = cornerColor.withValues(alpha: 0.10 * marks[2]));
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = cornerColor.withValues(alpha: 0.8 * marks[2]),
      );
      for (final p in pts) {
        canvas.drawCircle(p, 9, Paint()..color = cornerColor.withValues(alpha: 0.25 * marks[2]));
        canvas.drawCircle(p, 4.5, Paint()..color = Colors.white.withValues(alpha: marks[2]));
        canvas.drawCircle(p, 3, Paint()..color = cornerColor.withValues(alpha: marks[2]));
      }
    }
    // 3 파손 상황: 고른 면이 칠해지고, [CCTV 쪽]/[건너편] 알약에서 고른 칸이 분홍이다
    if (marks[3] > 0) {
      final a = marks[3];
      Path face(Offset shift) => Path()..addPolygon([for (final f in nearFace) pt(f + shift)], true);
      // 건너편: 차 뒤에 가려진 면이라 점선 테두리 + 옅은 칠
      final far = face(farShift);
      canvas.drawPath(far, Paint()..color = picAccentLightColor.withValues(alpha: 0.22 * a * side));
      _dashed(
        canvas,
        far,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = picAccentLightColor.withValues(alpha: 0.95 * a * side),
      );
      // CCTV 쪽: 보이는 옆면을 칠한다
      final near = face(Offset.zero);
      canvas.drawPath(near, Paint()..color = picAccentLightColor.withValues(alpha: 0.42 * a * (1 - side)));
      canvas.drawPath(
        near,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = picAccentLightColor.withValues(alpha: 0.95 * a * (1 - side)),
      );

      final r = at(situation);
      final half = r.width / 2;
      final pill = RRect.fromRectAndRadius(r, Radius.circular(r.height / 2));
      canvas.drawRRect(pill, Paint()..color = Colors.black.withValues(alpha: 0.45 * a));
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(r.left + half * side, r.top, half, r.height).deflate(2),
          Radius.circular(r.height / 2),
        ),
        Paint()..color = picAccentColor.withValues(alpha: a),
      );
      canvas.drawRRect(
        pill,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = Colors.white.withValues(alpha: 0.35 * a),
      );
      final size = (r.height * 0.42).clamp(9.0, 13.0);
      final on = Colors.white.withValues(alpha: a);
      _centered(
        canvas,
        'CCTV 쪽',
        Offset(r.left + half / 2, r.center.dy),
        Color.lerp(on, on.withValues(alpha: 0.6 * a), side)!,
        size,
      );
      _centered(
        canvas,
        '건너편',
        Offset(r.left + half * 1.5, r.center.dy),
        Color.lerp(on.withValues(alpha: 0.6 * a), on, side)!,
        size,
      );
    }
  }

  /// [path]를 점선으로 그린다.
  void _dashed(Canvas canvas, Path path, Paint paint) {
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 9) {
        canvas.drawPath(m.extractPath(d, math.min(d + 5, m.length)), paint);
      }
    }
  }

  void _centered(Canvas canvas, String text, Offset center, Color color, double size) {
    final p = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontFamily: appFontFamily, fontSize: size, fontWeight: FontWeight.w700, color: color),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    p.paint(canvas, center - Offset(p.width / 2, p.height / 2));
    p.dispose();
  }

  void _brackets(Canvas canvas, Rect r, Color color) {
    final len = math.min(r.width, r.height) * 0.35;
    final p = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    canvas.drawPath(
      Path()
        ..moveTo(r.left, r.top + len)
        ..lineTo(r.left, r.top)
        ..lineTo(r.left + len, r.top)
        ..moveTo(r.right - len, r.top)
        ..lineTo(r.right, r.top)
        ..lineTo(r.right, r.top + len)
        ..moveTo(r.right, r.bottom - len)
        ..lineTo(r.right, r.bottom)
        ..lineTo(r.right - len, r.bottom)
        ..moveTo(r.left + len, r.bottom)
        ..lineTo(r.left, r.bottom)
        ..lineTo(r.left, r.bottom - len),
      p,
    );
  }

  void _text(Canvas canvas, String text, Offset at, Color color) {
    final p = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: appFontFamily,
          fontSize: 11,
          letterSpacing: 1,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    p.paint(canvas, at);
    p.dispose();
  }

  @override
  bool shouldRepaint(StillFramePainter old) => true;
}

// ───────── design_pic에서 가져온 첫 화면 부품 ─────────

/// 어두운 반투명 유리 바탕 (레퍼런스 오른쪽 제품 화면).
BoxDecoration darkGlass({double radius = 18}) => BoxDecoration(
  borderRadius: BorderRadius.circular(radius),
  border: Border.all(color: picLineColor),
  gradient: LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [const Color(0xFF1C1A20).withValues(alpha: 0.72), const Color(0xFF0E0D10).withValues(alpha: 0.62)],
  ),
  boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.4), blurRadius: 40, offset: const Offset(0, 20))],
);

/// 배경 사진. 아주 천천히 확대·이동해 카메라가 움직이는 듯 보인다.
/// `assets/images/info_bg.jpg`가 없으면 코드로 만든 따뜻한 밤 조명 배경을 대신 보인다.
class DriftingPhoto extends StatelessWidget {
  const DriftingPhoto({super.key});

  static const asset = 'assets/images/info_bg.jpg';

  @override
  Widget build(BuildContext context) => Ambient(
    period: const Duration(seconds: 30),
    builder: (context, t, child) {
      final wave = 0.5 - 0.5 * math.cos(_tau * t);
      return Transform.scale(
        scale: 1.06 + 0.08 * wave,
        alignment: Alignment(0.4 * math.sin(_tau * t), 0.15 * math.cos(_tau * t)),
        child: child,
      );
    },
    child: RepaintBoundary(
      child: Image.asset(
        asset,
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        excludeFromSemantics: true,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) => const _FallbackNight(),
      ),
    ),
  );
}

/// 사진이 없을 때: 짙은 바탕에 주황·분홍 조명이 번진 밤 주차장 느낌.
class _FallbackNight extends StatelessWidget {
  const _FallbackNight();

  @override
  Widget build(BuildContext context) {
    Widget glow(Alignment at, double radius, Color color) => Positioned.fill(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(center: at, radius: radius, colors: [color, color.withValues(alpha: 0)]),
        ),
      ),
    );
    return Stack(
      children: [
        const Positioned.fill(child: ColoredBox(color: Color(0xFF141015))),
        glow(const Alignment(0.55, -0.35), 0.9, const Color(0xFFB8672E).withValues(alpha: 0.55)),
        glow(const Alignment(0.95, 0.6), 0.7, const Color(0xFFC92A85).withValues(alpha: 0.30)),
        glow(const Alignment(-0.2, 0.9), 0.8, const Color(0xFF6B3A1F).withValues(alpha: 0.45)),
        glow(const Alignment(0.2, -1.0), 0.5, const Color(0xFFFFD9A0).withValues(alpha: 0.25)),
      ],
    );
  }
}

typedef _Orb = ({double x, double y, double r, double speed, double phase, Color color});

final List<_Orb> _orbs = List.generate(11, (i) {
  final rnd = math.Random(i * 13 + 5);
  const colors = [Color(0xFFF5A35C), Color(0xFFFFD9A0), Color(0xFFF472B6), Color(0xFFFFFFFF)];
  return (
    x: rnd.nextDouble(),
    y: 0.15 + rnd.nextDouble() * 0.8,
    r: 40 + rnd.nextDouble() * 130,
    speed: 1.0 + rnd.nextInt(2),
    phase: rnd.nextDouble(),
    color: colors[i % colors.length],
  );
});

/// 카메라 앞을 지나가는 흐릿한 빛망울. 왼쪽에서 오른쪽으로 천천히 흐른다.
class BokehPainter extends CustomPainter {
  BokehPainter(this.t);

  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    for (final o in _orbs) {
      final x = ((o.x + t * o.speed) % 1.3 - 0.15) * size.width;
      final y = (o.y + 0.03 * math.sin(_tau * (t + o.phase))) * size.height;
      final pulse = 0.6 + 0.4 * math.sin(_tau * (t * 2 + o.phase));
      final c = Offset(x, y);
      final alpha = 0.10 + 0.10 * pulse;
      // 흐림 필터(MaskFilter.blur) 대신 가운데서 바깥으로 사라지는 원. 같은 느낌에 훨씬 가볍다
      canvas.drawCircle(
        c,
        o.r * 1.4,
        Paint()
          ..shader = RadialGradient(
            colors: [
              o.color.withValues(alpha: alpha),
              o.color.withValues(alpha: alpha * 0.6),
              o.color.withValues(alpha: 0),
            ],
            stops: const [0, 0.45, 1],
          ).createShader(Rect.fromCircle(center: c, radius: o.r * 1.4)),
      );
    }
  }

  @override
  bool shouldRepaint(BokehPainter old) => old.t != t;
}

/// 네 모서리만 그린 탐지 상자 (후보 썸네일 안).
class BracketPainter extends CustomPainter {
  const BracketPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size;
    final len = math.min(r.width, r.height) * 0.3;
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke;
    canvas.drawPath(
      Path()
        ..moveTo(r.left, r.top + len)
        ..lineTo(r.left, r.top)
        ..lineTo(r.left + len, r.top)
        ..moveTo(r.right - len, r.top)
        ..lineTo(r.right, r.top)
        ..lineTo(r.right, r.top + len)
        ..moveTo(r.right, r.bottom - len)
        ..lineTo(r.right, r.bottom)
        ..lineTo(r.right - len, r.bottom)
        ..moveTo(r.left + len, r.bottom)
        ..lineTo(r.left, r.bottom)
        ..lineTo(r.left, r.bottom - len),
      p,
    );
  }

  @override
  bool shouldRepaint(BracketPainter old) => old.color != color;
}

/// 3D 차 모델을 3°마다 렌더링한 120장(assets/images/car3d/f000~f119.webp)으로 [angle]도 방향의 차를 보인다.
/// 0°가 앞모습이고 각도가 커질수록 차가 시계 방향으로 돈다. 가장 가까운 한 장만 보인다
/// (두 장을 섞으면 차가 크게 보일 때 이중으로 겹쳐 흐릿해서, 대신 각도를 촘촘하게 뽑았다).
/// 처음 그릴 때 120장을 모두 미리 불러 둬서 돌 때 깜빡이지 않는다 (이용 안내는 화면이 열릴 때 미리 부른다).
class TurntableCar extends StatefulWidget {
  const TurntableCar({super.key, required this.angle});

  final double angle;

  static const frames = 120;
  static const aspect = 900 / 421; // 프레임 가로:세로

  static String _path(int i) => 'assets/images/car3d/f${i.toString().padLeft(3, '0')}.webp';

  /// 120장을 모두 미리 불러 둔다. 주차장에 먼저 보이는 앞모습 근처(-30°~+30°)부터 부른다.
  static void precacheAll(BuildContext context) {
    // 한 장이 풀면 약 1.5MB(900×421)라 120장이 약 180MB다. 그림 저장 공간이 기본 100MB면 오래된 각도가 밀려나고,
    // 다시 받는 동안 직전 각도가 그대로 보인다(옆으로 나가야 할 차가 앞모습으로 보임). 넉넉히 늘려 둔다
    final cache = PaintingBinding.instance.imageCache;
    if (cache.maximumSizeBytes < _cacheBytes) cache.maximumSizeBytes = _cacheBytes;
    final order = List.generate(frames, (i) => i)..sort((a, b) => _fromFront(a).compareTo(_fromFront(b)));
    for (final i in order) {
      precacheImage(AssetImage(_path(i)), context, onError: (_, _) {});
    }
  }

  static const _cacheBytes = 320 << 20;

  static int _fromFront(int i) => math.min(i, frames - i);

  @override
  State<TurntableCar> createState() => _TurntableCarState();
}

class _TurntableCarState extends State<TurntableCar> {
  bool _cached = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_cached) return;
    _cached = true;
    TurntableCar.precacheAll(context); // 이미 불러 둔 그림은 다시 받지 않는다
  }

  @override
  Widget build(BuildContext context) {
    const step = 360 / TurntableCar.frames;
    final i = ((widget.angle % 360 + 360) % 360 / step).round() % TurntableCar.frames;
    return Image.asset(
      TurntableCar._path(i),
      fit: BoxFit.contain,
      gaplessPlayback: true,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
  }
}

/// 연보라 선 주차 칸 [slots]개를 살짝 위에서 내려다본 원근으로 그린다. [center]는 가운데 칸의 바퀴 닿는 곳.
/// 칸 뒤쪽(화면 위)은 좁게, 앞쪽(화면 아래)은 넓게 그리고, 칸마다 뒤쪽에 바퀴 멈춤턱을 둔다(차가 뒤에서 들어오는 가운데 칸은 뺀다). 바닥은 칠하지 않는다.
class ParkingLotPainter extends CustomPainter {
  ParkingLotPainter({required this.center, required this.slotWidth, required this.slots});

  final Offset center;
  final double slotWidth;
  final int slots;

  static const _line = Color(0xFFC4AAD6); // 주차선: 흰빛 바탕에 맞춘 연보라 (보라 강조색을 흰색에 섞음)
  static const _stopTop = Color(0xFFF3F0F6); // 멈춤턱 윗면 (밝은 콘크리트)
  static const _stopFront = Color(0xFFCFC8D9); // 멈춤턱 앞면 (그늘진 콘크리트)
  static const _stopStripe = Color(0xFFE58AB8); // 멈춤턱 반사띠 (분홍 강조색)

  /// 칸 뒤쪽 폭 ÷ 앞쪽 폭. 작을수록 양옆 칸 선이 더 기운다 (비스듬히 선 차와 나란하게 맞춘 값).
  static const narrowing = 0.68;

  @override
  void paint(Canvas canvas, Size size) {
    final cx = center.dx;
    final backY = center.dy - slotWidth * 0.85;
    final frontY = center.dy + slotWidth * 0.40;
    const narrowing = ParkingLotPainter.narrowing; // 뒤쪽은 앞쪽보다 좁다
    double backX(double x) => cx + (x - cx) * narrowing;
    final halfRow = slotWidth * slots / 2;

    // 바퀴 멈춤턱: 윗면·앞면이 보이는 콘크리트 블록에 반사띠 두 줄, 아래 옅은 그림자
    for (var i = 0; i < slots; i++) {
      if (i == slots ~/ 2) continue;
      final mid = cx - halfRow + slotWidth * (i + 0.5);
      final y = backY + slotWidth * 0.12;
      final x = cx + (mid - cx) * (narrowing + 0.03);
      final w = slotWidth * 0.42;
      final top = slotWidth * 0.026; // 윗면 두께
      final front = slotWidth * 0.034; // 앞면 높이
      final r = Radius.circular(front * 0.5);
      canvas.drawOval(
        Rect.fromCenter(center: Offset(x, y + front + top * 0.2), width: w * 1.06, height: front * 0.9),
        Paint()..color = Colors.black.withValues(alpha: 0.08),
      );
      final frontRect = Rect.fromLTWH(x - w / 2, y, w, front);
      canvas.drawRRect(RRect.fromRectAndCorners(frontRect, bottomLeft: r, bottomRight: r), Paint()..color = _stopFront);
      final topRect = Rect.fromLTWH(x - w / 2 + top * 0.6, y - top, w - top * 1.2, top);
      canvas.drawRRect(RRect.fromRectAndCorners(topRect, topLeft: r, topRight: r), Paint()..color = _stopTop);
      for (final k in [-0.24, 0.24]) {
        final sx = x + w * k;
        canvas.drawPath(
          Path()
            ..moveTo(sx - w * 0.05, y)
            ..lineTo(sx + w * 0.05, y)
            ..lineTo(sx + w * 0.055, y + front)
            ..lineTo(sx - w * 0.055, y + front)
            ..close(),
          Paint()..color = _stopStripe,
        );
        canvas.drawRect(
          Rect.fromLTWH(sx - w * 0.045, y - top, w * 0.09, top),
          Paint()..color = _stopStripe.withValues(alpha: 0.55),
        );
      }
    }

    // 주차선: 앞쪽이 조금 굵고 뒤쪽이 가는 띠
    final paint = Paint()..color = _line;
    for (var i = 0; i <= slots; i++) {
      final x = cx - halfRow + slotWidth * i;
      final front = slotWidth * 0.022;
      final back = front * narrowing * 0.8;
      final quad = Path()
        ..moveTo(backX(x) - back, backY)
        ..lineTo(backX(x) + back, backY)
        ..lineTo(x + front, frontY)
        ..lineTo(x - front, frontY)
        ..close();
      canvas.drawPath(quad, paint);
    }
  }

  @override
  bool shouldRepaint(ParkingLotPainter old) => old.center != center || old.slotWidth != slotWidth || old.slots != slots;
}

/// CCTV 상자가 접혀 된 폴더. [k] 0이면 둥근 네모 상자, 1이면 탭이 달린 보라·분홍 폴더(앞 덮개와 영상 표시)다.
class FolderPainter extends CustomPainter {
  const FolderPainter(this.k);

  final double k;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final radius = 20 + (10 - 20) * k;
    final tabH = h * 0.16 * k;
    final tabW = w * 0.42;
    final body = Rect.fromLTWH(0, tabH, w, h - tabH);

    // 뒤판 + 탭
    final back = Path()
      ..addRRect(RRect.fromRectAndRadius(body, Radius.circular(radius)))
      ..addRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(0, 0, tabW, tabH + radius),
          topLeft: Radius.circular(radius * 0.8),
          topRight: Radius.circular(radius * 0.8),
        ),
      );
    final dark = [const Color(0xFF2A2640), const Color(0xFF1E1B2E)];
    const backColors = [Color(0xFF9B6FC0), Color(0xFF8A4F86)];
    final full = Offset.zero & size;
    canvas.drawShadow(back, venomAccentLightColor.withValues(alpha: 0.5 * k), 12, false);
    canvas.drawPath(
      back,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color.lerp(dark[0], backColors[0], k)!, Color.lerp(dark[1], backColors[1], k)!],
        ).createShader(full),
    );

    // 뒤판 위로 살짝 보이는 종이 (영상 자료)
    if (k > 0.3) {
      final a = ((k - 0.3) / 0.7).clamp(0.0, 1.0);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.12, tabH + h * 0.06 - h * 0.05 * a, w * 0.76, h * 0.5),
          Radius.circular(radius * 0.5),
        ),
        Paint()..color = Colors.white.withValues(alpha: 0.9 * a),
      );
    }

    // 앞 덮개: 폴더가 될수록 아래에서 올라와 몸통 아래쪽을 덮는다
    final flapTop = tabH + (h - tabH) * (1 - 0.72 * k);
    final flap = RRect.fromRectAndRadius(Rect.fromLTWH(0, flapTop, w, h - flapTop), Radius.circular(radius));
    canvas.drawRRect(
      flap,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color.lerp(dark[0], venomAccentLightColor, k)!, Color.lerp(dark[1], venomAccentPinkColor, k)!],
        ).createShader(full),
    );
    canvas.drawRRect(
      flap,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.white.withValues(alpha: 0.25 * k),
    );

    // 덮개 위 영상 표시 (재생 삼각형)
    if (k > 0.6) {
      final a = ((k - 0.6) / 0.4).clamp(0.0, 1.0);
      final c = Offset(w / 2, flapTop + (h - flapTop) / 2);
      final s = math.min(w, h - flapTop) * 0.16;
      canvas.drawPath(
        Path()
          ..moveTo(c.dx - s * 0.7, c.dy - s)
          ..lineTo(c.dx + s, c.dy)
          ..lineTo(c.dx - s * 0.7, c.dy + s)
          ..close(),
        Paint()..color = Colors.white.withValues(alpha: 0.95 * a),
      );
    }
  }

  @override
  bool shouldRepaint(FolderPainter old) => old.k != k;
}
