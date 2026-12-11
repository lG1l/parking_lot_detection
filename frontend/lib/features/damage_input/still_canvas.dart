import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/models/analysis.dart';
import '../../core/widgets/common.dart' show WordText;
import 'geometry.dart';

/// 정지 장면 위에 그릴 것. 좌표는 모두 원본 픽셀이다.
/// [detections]는 마우스를 올린 차를 칠하는 데만 쓴다. 평소에는 차량 표시를 하지 않는다 (D-221).
class StillOverlay {
  const StillOverlay({
    this.detections = const [],
    this.hoveredDetId,
    this.selectedPolygon,
    this.selectedStrong = false,
    this.damageBox,
    this.damageCornersOnly = false,
    this.corners = const [],
    this.frontEdge,
    this.edges = const [],
    this.edgesClickable = false,
    this.reviewBoxes = const [],
    this.reviewDragBox,
  });

  final List<Detection> detections;
  final int? hoveredDetId;
  final List<Pt>? selectedPolygon;

  /// 고르는 단계(①)에서는 진하게, 뒤 단계에서는 옅게 칠한다 (D-221, D-222).
  final bool selectedStrong;
  final Box? damageBox;

  /// 파손 부위를 그리는 단계(③)에서는 사각형 대신 빨간 네 모서리만 그린다 (캔버스, D-237).
  final bool damageCornersOnly;
  final List<Pt> corners;
  final int? frontEdge;
  final List<int> edges;
  final bool edgesClickable;

  /// 관리자 검수에서 더 가리려고 표시한 곳(번호를 붙인다)과 지금 그리고 있는 박스 (D-460).
  final List<Box> reviewBoxes;
  final Box? reviewDragBox;
}

/// 원본 크기 [natural]의 이미지를 주어진 폭 안에 비율을 지켜 보여주고, 입력을 원본 좌표로 넘긴다.
/// 표시 영역을 이미지 크기에 딱 맞추므로 여백이 없고, 화면 좌표 ÷ 배율 = 원본 좌표다 (05장 5.6·5.7).
///
/// 버튼은 사진 구석을 가리지 않게 사진 바깥 위쪽 줄([stillToolsHeight])에 둔다.
/// 오른쪽 위 돋보기 [+]·[−]로 사진을 확대한다 (D-293). 표시 영역의 크기는 그대로이고, 그 안에서 사진만
/// 커져 잘려 보인다. 확대한 상태에서는 드래그로 사진을 옮긴다. 파손 부위를 드래그하는 단계([onDragStart]가
/// 있을 때)는 왼쪽 위 [사진]·[파손 부위] 버튼으로 드래그할 대상을 고른다. 처음은 [파손 부위](사각형 그리기)다.
/// 바닥 모서리 단계([onPointDrag]가 있을 때)는 찍은 점을 눌러 끌면 그 점이 옮겨진다 (D-368).
/// 확대·이동 중에도 누른 위치는 (화면 좌표 + 이동량) ÷ (배율 × 확대) = 원본 좌표로 바꿔 넘긴다.
class StillCanvas extends StatefulWidget {
  const StillCanvas({
    super.key,
    required this.imageUrl,
    required this.natural,
    required this.overlay,
    this.onTap,
    this.onHover,
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
    this.onEdgeTap,
    this.onPointDrag,
    this.onPointDragEnd,
    this.onImageError,
    this.maxHeight = 560,
    this.drawLabel = '파손 부위',
  });

  final String imageUrl;
  final Size natural;
  final StillOverlay overlay;
  final void Function(double x, double y)? onTap;
  final void Function(double x, double y)? onHover;
  final void Function(Pt p)? onDragStart;
  final void Function(Pt p)? onDragUpdate;
  final VoidCallback? onDragEnd;
  final void Function(int edge)? onEdgeTap;

  /// 찍은 바닥 모서리([StillOverlay.corners])의 [index]번 점을 끌어 [p]로 옮겼다. 끝나면 [onPointDragEnd].
  final void Function(int index, Pt p)? onPointDrag;
  final VoidCallback? onPointDragEnd;
  final VoidCallback? onImageError;
  final double maxHeight;

  /// 왼쪽 위 버튼에서 사각형 그리기를 부르는 이름.
  final String drawLabel;

  @override
  State<StillCanvas> createState() => _StillCanvasState();
}

/// 사진 위 도구 줄에서 사진 윗변까지의 높이(버튼 줄 + 간격). 옆 패널을 이만큼 내리면 사진과 윗변이 맞는다.
/// 버튼이 적은 단계에서도 같은 높이라 단계를 옮겨도 사진이 움직이지 않는다.
const stillToolsHeight = _toolsRowHeight + _toolsGap;
const _toolsRowHeight = 48.0;
const _toolsGap = 12.0;

/// 확대 단계. [+]·[−]를 누를 때마다 한 단계씩 움직인다 (D-293).
const stillZoomLevels = [1.0, 1.5, 2.0, 3.0, 4.0];

class _StillCanvasState extends State<StillCanvas> {
  static const _edgeHitPx = 10.0;

  /// 찍은 점을 잡을 수 있는 거리(화면 px). 점 지름(10)보다 넉넉히 잡는다.
  static const _pointHitPx = 14.0;

  /// 파손 부위 단계에서 드래그로 사진을 옮길지([사진]) 사각형을 그릴지([파손 부위]).
  bool _movePhoto = false;

  /// 끌고 있는 바닥 모서리 번호와, 마우스가 올라가 있는 점 번호.
  int? _dragPoint;
  int? _hoverPoint;

  @override
  void didUpdateWidget(StillCanvas old) {
    super.didUpdateWidget(old);
    // 파손 부위 단계에 새로 들어오면 늘 [파손 부위]부터
    if (old.onDragStart == null && widget.onDragStart != null) _movePhoto = false;
  }

  /// 확대된 사진 위 좌표 [content] 가까이에 있는 찍은 점 번호. 없으면 null.
  int? _pointAt(Offset content, double scale) {
    final corners = widget.overlay.corners;
    int? best;
    var bestDist = _pointHitPx;
    for (var i = 0; i < corners.length; i++) {
      final d = (Offset(corners[i].x * scale, corners[i].y * scale) - content).distance;
      if (d <= bestDist) {
        best = i;
        bestDist = d;
      }
    }
    return best;
  }

  int get _w => widget.natural.width.round();
  int get _h => widget.natural.height.round();

  int _zoomIndex = 0;

  /// 확대한 사진에서 표시 영역 왼쪽 위가 가리키는 위치(확대된 화면 px). 0 ~ 크기 × (확대 − 1).
  Offset _pan = Offset.zero;
  bool _panning = false;

  /// 마지막으로 그린 표시 영역 크기. [+]·[−]로 화면 가운데를 기준으로 확대할 때 쓴다.
  Size _view = Size.zero;

  double get _zoom => stillZoomLevels[_zoomIndex];

  Offset _clampPan(Offset p, Size view, double zoom) =>
      Offset(p.dx.clamp(0, view.width * (zoom - 1)), p.dy.clamp(0, view.height * (zoom - 1)));

  /// 표시 영역 가운데를 그대로 두고 확대 단계를 바꾼다.
  void _setZoom(int index) {
    final old = _zoom;
    final next = stillZoomLevels[index];
    final center = Offset(_view.width / 2, _view.height / 2);
    setState(() {
      _zoomIndex = index;
      _pan = _clampPan((_pan + center) * (next / old) - center, _view, next);
    });
  }

  /// 화면 좌표 → 확대된 사진 위 좌표.
  Offset _content(Offset local) => local + _pan;

  Pt _pt(Offset local, double scale) => toImagePoint(local.dx, local.dy, scale, _w, _h);

  void _tap(Offset local, double scale) {
    final o = widget.overlay;
    if (o.edgesClickable && o.corners.length == 4 && widget.onEdgeTap != null) {
      var best = -1;
      var bestDist = _edgeHitPx;
      for (var i = 0; i < 4; i++) {
        final a = o.corners[i];
        final b = o.corners[(i + 1) % 4];
        final d = distanceToSegment(local.dx, local.dy, a.x * scale, a.y * scale, b.x * scale, b.y * scale);
        if (d <= bestDist) {
          best = i;
          bestDist = d;
        }
      }
      if (best >= 0) widget.onEdgeTap!(best);
      return;
    }
    widget.onTap?.call(local.dx / scale, local.dy / scale);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final baseScale = math.min(
          constraints.maxWidth / widget.natural.width,
          widget.maxHeight / widget.natural.height,
        );
        final size = Size(widget.natural.width * baseScale, widget.natural.height * baseScale);
        // 창 폭이 바뀌어 표시 영역이 달라지면 이동량을 새 범위 안으로 넣는다
        if (size != _view) {
          _pan = _view == Size.zero
              ? Offset.zero
              : _clampPan(
                  Offset(_pan.dx * size.width / _view.width, _pan.dy * size.height / _view.height),
                  size,
                  _zoom,
                );
          _view = size;
        }
        final zoom = _zoom;
        final scale = baseScale * zoom; // 원본 1px이 확대된 화면에서 몇 px인지
        final drawStep = widget.onDragStart != null;
        final dragging = drawStep && !_movePhoto; // 파손 부위 단계에서 [파손 부위]를 골랐다
        final canPan = zoom > 1 && !dragging;
        final points = widget.onPointDrag != null; // 바닥 모서리 단계: 찍은 점을 끌어 옮긴다
        final cursor = _dragPoint != null
            ? SystemMouseCursors.grabbing
            : points && _hoverPoint != null
            ? SystemMouseCursors.grab
            : dragging
            ? SystemMouseCursors.precise
            : canPan
            ? (_panning ? SystemMouseCursors.grabbing : SystemMouseCursors.grab)
            : SystemMouseCursors.click;
        final anyPan = points || dragging || canPan;
        final dragTarget = _DragTargetButtons(
          movePhoto: _movePhoto,
          drawLabel: widget.drawLabel,
          onChanged: (move) => setState(() => _movePhoto = move),
        );
        final zoomButtons = _ZoomButtons(
          zoom: zoom,
          onZoomIn: _zoomIndex < stillZoomLevels.length - 1 ? () => _setZoom(_zoomIndex + 1) : null,
          onZoomOut: _zoomIndex > 0 ? () => _setZoom(_zoomIndex - 1) : null,
        );
        final photo = SizedBox.fromSize(
          size: size,
          child: Stack(
            children: [
              Positioned.fill(
                child: MouseRegion(
                  cursor: cursor,
                  onHover: (e) {
                    final c = _content(e.localPosition);
                    widget.onHover?.call(c.dx / scale, c.dy / scale);
                    if (points) {
                      final p = _pointAt(c, scale);
                      if (p != _hoverPoint) setState(() => _hoverPoint = p);
                    }
                  },
                  child: GestureDetector(
                    key: const Key('still-photo'), // 테스트가 사진 자리를 찾는다
                    behavior: HitTestBehavior.opaque,
                    // 누른 곳부터 드래그로 친다. 사진이 손가락을 그대로 따라오고, 파손 사각형도 누른 점에서 시작한다
                    dragStartBehavior: DragStartBehavior.down,
                    // 트랙패드 두 손가락 스크롤은 받지 않고 페이지 스크롤로 넘긴다
                    supportedDevices: const {
                      PointerDeviceKind.mouse,
                      PointerDeviceKind.touch,
                      PointerDeviceKind.stylus,
                      PointerDeviceKind.invertedStylus,
                    },
                    onTapUp: (e) => _tap(_content(e.localPosition), scale),
                    // 찍은 점 위에서 시작하면 그 점을 옮기고, 아니면 사각형 그리기나 사진 옮기기
                    onPanStart: !anyPan
                        ? null
                        : (e) {
                            final c = _content(e.localPosition);
                            final p = points ? _pointAt(c, scale) : null;
                            if (p != null) {
                              setState(() => _dragPoint = p);
                            } else if (dragging) {
                              widget.onDragStart!(_pt(c, scale));
                            } else if (canPan) {
                              setState(() => _panning = true);
                            }
                          },
                    onPanUpdate: !anyPan
                        ? null
                        : (e) {
                            final p = _dragPoint;
                            if (p != null) {
                              widget.onPointDrag!(p, _pt(_content(e.localPosition), scale));
                            } else if (dragging) {
                              widget.onDragUpdate?.call(_pt(_content(e.localPosition), scale));
                            } else if (_panning) {
                              setState(() => _pan = _clampPan(_pan - e.delta, size, zoom));
                            }
                          },
                    onPanEnd: !anyPan
                        ? null
                        : (_) {
                            if (_dragPoint != null) {
                              setState(() => _dragPoint = null);
                              widget.onPointDragEnd?.call();
                            } else if (dragging) {
                              widget.onDragEnd?.call();
                            } else if (_panning) {
                              setState(() => _panning = false);
                            }
                          },
                    child: ClipRect(
                      child: Stack(
                        clipBehavior: Clip.hardEdge,
                        children: [
                          Positioned(
                            left: -_pan.dx,
                            top: -_pan.dy,
                            width: size.width * zoom,
                            height: size.height * zoom,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Image.network(
                                  widget.imageUrl,
                                  fit: BoxFit.fill,
                                  webHtmlElementStrategy: WebHtmlElementStrategy.prefer,
                                  errorBuilder: (context, error, stack) {
                                    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onImageError?.call());
                                    return const ColoredBox(color: Colors.black12);
                                  },
                                ),
                                IgnorePointer(child: CustomPaint(painter: _OverlayPainter(widget.overlay, scale))),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
        // 사진 폭에 맞춘 도구 줄: 왼쪽 "드래그" 글자와 대상 버튼, 오른쪽 확대 버튼
        return Center(
          child: SizedBox(
            width: size.width,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: _toolsRowHeight,
                  child: Row(
                    children: [
                      if (drawStep) ...[
                        const WordText(
                          '드래그',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: subColor),
                        ),
                        const SizedBox(width: 10),
                        dragTarget,
                      ],
                      const Spacer(),
                      zoomButtons,
                    ],
                  ),
                ),
                const SizedBox(height: _toolsGap),
                ClipRRect(borderRadius: BorderRadius.circular(stillRadius), child: photo),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 파손 부위 단계에서 사진 바깥 왼쪽 위에 두는 [사진]·[파손 부위]([StillCanvas.drawLabel]). 고른 쪽을 드래그한다.
/// 돋보기 버튼과 같은 반투명 흰 바탕이다.
class _DragTargetButtons extends StatelessWidget {
  const _DragTargetButtons({required this.movePhoto, required this.drawLabel, required this.onChanged});

  final bool movePhoto;
  final String drawLabel;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget button(String label, bool move) {
      final selected = movePhoto == move;
      return Semantics(
        button: true,
        selected: selected,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => onChanged(move),
          child: Container(
            constraints: const BoxConstraints(minHeight: 40),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? pillColor : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: WordText(
              label,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: selected ? whiteColor : inkColor),
            ),
          ),
        ),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: surfaceColor.withValues(alpha: 0.9), // 사진 위 어두운 판
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: lineColor),
        boxShadow: cardShadow,
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Row(mainAxisSize: MainAxisSize.min, children: [button('사진', true), button(drawLabel, false)]),
      ),
    );
  }
}

/// 사진 바깥 오른쪽 위의 돋보기 [+]·[−]. 반투명 흰 바탕에 지금 배율을 함께 보인다 (D-293).
class _ZoomButtons extends StatelessWidget {
  const _ZoomButtons({required this.zoom, required this.onZoomIn, required this.onZoomOut});

  final double zoom;
  final VoidCallback? onZoomIn;
  final VoidCallback? onZoomOut;

  @override
  Widget build(BuildContext context) {
    final label = zoom == zoom.roundToDouble() ? '${zoom.round()}배' : '$zoom배';
    return DecoratedBox(
      decoration: BoxDecoration(
        color: surfaceColor.withValues(alpha: 0.9), // 사진 위 어두운 판
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: lineColor),
        boxShadow: cardShadow,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(tooltip: '사진 축소', onPressed: onZoomOut, color: inkColor, icon: const Icon(Icons.zoom_out)),
          SizedBox(
            width: 40,
            child: WordText(
              label,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: inkColor),
            ),
          ),
          IconButton(tooltip: '사진 확대', onPressed: onZoomIn, color: inkColor, icon: const Icon(Icons.zoom_in)),
        ],
      ),
    );
  }
}

class _OverlayPainter extends CustomPainter {
  _OverlayPainter(this.o, this.scale);

  final StillOverlay o;
  final double scale;

  static const _lightAlpha = 0.25;
  static const _strongAlpha = 0.6;

  void _fill(Canvas canvas, List<Pt> polygon, double alpha) {
    final path = Path()..addPolygon(polygon.map(_off).toList(), true);
    canvas.drawPath(path, Paint()..color = vehicleColor.withValues(alpha: alpha));
  }

  Rect _rect(Box b) => Rect.fromLTRB(b[0] * scale, b[1] * scale, b[2] * scale, b[3] * scale);
  Offset _off(Pt p) => Offset(p.x * scale, p.y * scale);

  @override
  void paint(Canvas canvas, Size size) {
    // 사각형과 윤곽선은 그리지 않는다. 마우스를 올린 차는 옅게, 고른 차는 ①에서 진하게, 뒤 단계에서 옅게 칠한다 (D-221, D-222).
    // 고른 차량은 노랑, 파손 부위는 주황(그리는 단계는 빨간 네 모서리), 바닥 변은 파랑, 고른 파손 변은 빨강 (D-190, D-237)
    for (final d in o.detections) {
      if (d.detId == o.hoveredDetId) _fill(canvas, d.polygon, _lightAlpha);
    }
    final selected = o.selectedPolygon;
    if (selected != null) _fill(canvas, selected, o.selectedStrong ? _strongAlpha : _lightAlpha);
    final damage = o.damageBox;
    if (damage != null) {
      final r = _rect(damage);
      if (o.damageCornersOnly) {
        // 그리는 단계: 네 모서리 안을 옅은 빨강으로 채우고 빨간 네 모서리를 그린다 (D-296)
        canvas.drawRect(r, Paint()..color = damageDragColor.withValues(alpha: 0.2));
        _cornerMarks(canvas, r);
      } else {
        canvas.drawRect(r, Paint()..color = damageColor.withValues(alpha: 0.15));
        canvas.drawRect(
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3
            ..color = damageColor,
        );
      }
    }
    for (final (i, box) in o.reviewBoxes.indexed) {
      _reviewBox(canvas, _rect(box), i + 1);
    }
    final drawing = o.reviewDragBox;
    if (drawing != null) _reviewBox(canvas, _rect(drawing), null);
    // 바닥 변: 찍은 점을 차례로 잇고, 네 점이면 닫는다. 파랑 선 아래에 옅은 빛 번짐을 깐다 (캔버스, D-237)
    final n = o.corners.length;
    for (var i = 0; i < (n == 4 ? 4 : n - 1); i++) {
      final a = _off(o.corners[i]);
      final b = _off(o.corners[(i + 1) % n]);
      // 선은 굵기 2(변을 고르는 단계는 3), 번짐 7로 얇게 그린다 (D-295)
      canvas.drawLine(
        a,
        b,
        Paint()
          ..strokeWidth = 7
          ..strokeCap = StrokeCap.round
          ..color = cornerColor.withValues(alpha: _glowAlpha),
      );
      canvas.drawLine(
        a,
        b,
        Paint()
          ..strokeWidth = o.edgesClickable ? 3 : 2
          ..strokeCap = StrokeCap.round
          ..color = cornerColor,
      );
    }
    if (n == 4) {
      // 고른 변은 형광 선: 파손 변은 빨간 형광, 앞쪽 변은 초록 형광 (D-295)
      for (final i in o.edges) {
        _neonLine(canvas, _off(o.corners[i]), _off(o.corners[(i + 1) % 4]), chosenEdgeColor);
      }
      // 파손 변과 같은 변이면 빨강 위에 초록 점선으로 겹쳐 둘 다 보이게 한다 (D-212)
      final front = o.frontEdge;
      if (front != null) {
        _neonLine(
          canvas,
          _off(o.corners[front]),
          _off(o.corners[(front + 1) % 4]),
          frontEdgeColor,
          dashed: o.edges.contains(front),
        );
      }
    }
    // 찍은 점은 번호 없이 점만 그린다 (D-232). 파랑 점에 흰 테두리, 둘레에 옅은 빛 번짐 (캔버스, D-237).
    // 점이 사진을 덜 가리도록 지름 10·번짐 20으로 줄였다 (D-294)
    for (final corner in o.corners) {
      final c = _off(corner);
      canvas.drawCircle(c, 10, Paint()..color = cornerColor.withValues(alpha: _glowAlpha));
      canvas.drawCircle(c, 5, Paint()..color = cornerColor);
      canvas.drawCircle(
        c,
        5,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = floorEdgeColor,
      );
    }
  }

  static const _glowAlpha = 0.25;

  /// 검수에서 표시한 곳: 옅은 빨강 바탕에 빨간 테두리. 번호가 있으면 왼쪽 위(자리가 없으면 안쪽)에 붙인다.
  void _reviewBox(Canvas canvas, Rect r, int? number) {
    canvas.drawRect(r, Paint()..color = dangerColor.withValues(alpha: 0.2));
    canvas.drawRect(
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = chosenEdgeColor,
    );
    if (number == null) return;
    final text = TextPainter(
      text: TextSpan(
        text: '$number',
        style: const TextStyle(fontFamily: appFontFamily, fontSize: 12, fontWeight: FontWeight.w700, color: whiteColor),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final height = text.height + 4;
    final tag = Rect.fromLTWH(r.left - 1, r.top >= height ? r.top - height : r.top, text.width + 10, height);
    canvas.drawRect(tag, Paint()..color = dangerColor);
    text.paint(canvas, tag.topLeft + const Offset(5, 2));
    text.dispose();
  }

  /// 사각형의 네 모서리에 ㄱ자 표시만 그린다. 팔 길이는 10px, 작은 사각형이면 변의 1/3까지 줄인다.
  void _cornerMarks(Canvas canvas, Rect r) {
    final arm = math.min(10.0, math.min(r.width, r.height) / 3);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.square
      ..color = damageDragColor;
    for (final (corner, dx, dy) in [
      (r.topLeft, 1.0, 1.0),
      (r.topRight, -1.0, 1.0),
      (r.bottomLeft, 1.0, -1.0),
      (r.bottomRight, -1.0, -1.0),
    ]) {
      canvas.drawPath(
        Path()
          ..moveTo(corner.dx, corner.dy + dy * arm)
          ..lineTo(corner.dx, corner.dy)
          ..lineTo(corner.dx + dx * arm, corner.dy),
        paint,
      );
    }
  }

  /// 형광 선: 흐린 넓은 빛(굵기 14) 위에 진한 선(굵기 4), 가운데 옅은 흰 줄(굵기 1.5)을 겹친다 (D-295).
  void _neonLine(Canvas canvas, Offset a, Offset b, Color color, {bool dashed = false}) {
    void line(Paint p) => dashed ? _dashedLine(canvas, a, b, p) : canvas.drawLine(a, b, p);
    line(
      Paint()
        ..strokeWidth = 14
        ..strokeCap = StrokeCap.round
        ..color = color.withValues(alpha: 0.45)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    line(
      Paint()
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round
        ..color = color,
    );
    line(
      Paint()
        ..strokeWidth = 1.5
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withValues(alpha: 0.6),
    );
  }

  void _dashedLine(Canvas canvas, Offset a, Offset b, Paint paint) {
    const dash = 10.0;
    final length = (b - a).distance;
    if (length == 0) return;
    final step = (b - a) / length;
    for (var t = 0.0; t < length; t += dash * 2) {
      canvas.drawLine(a + step * t, a + step * math.min(t + dash, length), paint);
    }
  }

  @override
  bool shouldRepaint(_OverlayPainter old) => true;
}
