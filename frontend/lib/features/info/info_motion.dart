import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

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

/// 화면에 들어오면 한 번 아래에서 떠오르며 나타난다.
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
  ScrollPosition? _position;
  double _viewHeight = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (reduceMotion(context)) {
      _c.value = 1;
      return;
    }
    _viewHeight = MediaQuery.sizeOf(context).height;
    final position = Scrollable.maybeOf(context)?.position;
    if (position != _position) {
      _position?.removeListener(_check);
      _position = position;
      _position?.addListener(_check);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  void _check() {
    if (!mounted || _c.status != AnimationStatus.dismissed) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    if (box.localToGlobal(Offset.zero).dy < _viewHeight * 0.92) {
      _c.forward();
      _position?.removeListener(_check);
    }
  }

  @override
  void dispose() {
    _position?.removeListener(_check);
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
/// 장면 위치는 스크롤 값(`pixels`)으로 바로 계산해 같은 프레임 안에서 정확히 붙어 있게 하고,
/// [builder]에 넘기는 진행도는 실제 진행도를 짧게 부드럽게 따라가게 한다. 마우스 휠이 한 칸씩 뚝뚝 움직여도
/// 장면 안 물체는 미끄러지듯 움직인다. "동작 줄이기"가 켜져 있으면 바로 따라간다.
class StickyScene extends StatefulWidget {
  const StickyScene({super.key, required this.length, required this.builder});

  final double length;
  final Widget Function(BuildContext context, double progress, Size view) builder;

  @override
  State<StickyScene> createState() => _StickySceneState();
}

class _StickySceneState extends State<StickyScene> with SingleTickerProviderStateMixin {
  /// 1초에 남은 거리의 몇 배를 따라잡는지. 클수록 빨리 따라간다 (12면 약 0.2초 안에 거의 다 따라잡는다).
  static const _follow = 12.0;

  ScrollPosition? _position;
  double? _contentTop; // 스크롤 내용 안에서 장면 맨 위 위치
  double _shown = 0; // 화면에 쓰는 진행도 (부드럽게 따라가는 값)
  late final Ticker _ticker = createTicker(_tick);
  Duration _last = Duration.zero;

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
    _ticker.dispose();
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
    if (!mounted) return;
    final target = _target(MediaQuery.sizeOf(context));
    if (reduceMotion(context)) {
      _shown = target;
    } else if (!_ticker.isActive && (target - _shown).abs() > 0.0005) {
      _last = Duration.zero;
      _ticker.start();
    }
    setState(() {}); // 붙어 있는 위치는 이번 프레임에 바로 맞춘다
  }

  void _tick(Duration elapsed) {
    if (!mounted) return;
    final dt = _last == Duration.zero ? 1 / 60 : (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    final target = _target(MediaQuery.sizeOf(context));
    final k = 1 - math.exp(-_follow * dt);
    setState(() => _shown += (target - _shown) * k);
    if ((target - _shown).abs() <= 0.0005) {
      setState(() => _shown = target);
      _ticker.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureTop());
    final view = MediaQuery.sizeOf(context);
    final height = view.height * widget.length;
    final travel = height - view.height;
    final pixels = _position?.hasPixels ?? false ? _position!.pixels : 0.0;
    final pinned = _contentTop == null ? 0.0 : (pixels - _contentTop!).clamp(0.0, travel);
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          Positioned(left: 0, right: 0, top: pinned, height: view.height, child: widget.builder(context, _shown, view)),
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

/// 정지 장면 그림. 주차장을 비스듬히 내려다본 CCTV 한 장면 위에 [marks] 네 가지가 차례로 켜진다:
/// 0 고른 차량(노랑) · 1 파손 부위(빨간 모서리) · 2 바닥 네 모서리(파랑) · 3 가려진 번호판.
/// 표시 색은 실제 입력 화면과 같다 (theme.dart의 vehicleColor 등).
class StillFramePainter extends CustomPainter {
  StillFramePainter({required this.marks, required this.glow, required this.t});

  final List<double> marks;
  final double glow;
  final double t; // 반복 시간 (깜빡임·주사선)

  static const myCar = Rect.fromLTWH(0.38, 0.44, 0.22, 0.24);
  static const damage = Rect.fromLTWH(0.52, 0.56, 0.09, 0.09);
  static const floor = [Offset(0.33, 0.72), Offset(0.65, 0.72), Offset(0.70, 0.90), Offset(0.28, 0.90)];
  static const plate = Rect.fromLTWH(0.745, 0.43, 0.075, 0.04);

  /// 꼬리표가 가리키는 자리 (장면 안 비율).
  static const targets = [Offset(0.40, 0.48), Offset(0.565, 0.605), Offset(0.30, 0.86), Offset(0.78, 0.45)];

  @override
  void paint(Canvas canvas, Size size) {
    Rect at(Rect f) =>
        Rect.fromLTWH(f.left * size.width, f.top * size.height, f.width * size.width, f.height * size.height);
    Offset pt(Offset f) => Offset(f.dx * size.width, f.dy * size.height);
    final frame = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(20));

    // 장면 뒤 보라 빛
    canvas.drawRRect(
      frame.inflate(10),
      Paint()
        ..color = venomAccentLightColor.withValues(alpha: 0.35 * glow)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 50),
    );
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

    // 세워 둔 차들
    void car(Rect f, {double alpha = 1}) {
      final r = RRect.fromRectAndRadius(at(f), Radius.circular(size.width * 0.02));
      canvas.drawRRect(r, Paint()..color = Colors.white.withValues(alpha: 0.07 * alpha));
      canvas.drawRRect(
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = Colors.white.withValues(alpha: 0.16 * alpha),
      );
      // 앞유리
      final g = at(Rect.fromLTWH(f.left + f.width * 0.15, f.top + f.height * 0.12, f.width * 0.7, f.height * 0.22));
      canvas.drawRRect(
        RRect.fromRectAndRadius(g, Radius.circular(size.width * 0.01)),
        Paint()..color = Colors.white.withValues(alpha: 0.06 * alpha),
      );
    }

    car(const Rect.fromLTWH(0.10, 0.40, 0.18, 0.22));
    car(myCar);
    car(const Rect.fromLTWH(0.70, 0.30, 0.17, 0.20));
    car(const Rect.fromLTWH(0.72, 0.62, 0.20, 0.26), alpha: 0.8);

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
    // 3 가려진 번호판: 모자이크 칸
    if (marks[3] > 0) {
      final r = at(plate);
      const cols = 6;
      const rows = 2;
      for (var i = 0; i < cols; i++) {
        for (var j = 0; j < rows; j++) {
          final shade = 0.25 + 0.35 * ((i * 7 + j * 3) % 5) / 4;
          canvas.drawRect(
            Rect.fromLTWH(
              r.left + r.width * i / cols,
              r.top + r.height * j / rows,
              r.width / cols + 0.5,
              r.height / rows + 0.5,
            ),
            Paint()..color = Colors.white.withValues(alpha: shade * marks[3]),
          );
        }
      }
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
          fontFamily: 'Pretendard',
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
