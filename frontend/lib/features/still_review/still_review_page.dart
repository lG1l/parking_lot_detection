import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/api/api.dart';
import '../../core/api/api_error.dart';
import '../../core/browser/browser.dart';
import '../../core/constants.dart';
import '../../core/format.dart';
import '../../core/models/analysis.dart';
import '../../core/session.dart';
import '../../core/widgets/common.dart';
import '../damage_input/geometry.dart';
import '../damage_input/still_canvas.dart';
import '../video_status/status_rules.dart';
import '../video_status/video_status_page.dart';

/// 정지 장면 검수 (관리자, D-459·D-460). 마스킹된 장면을 보고 이상이 없으면 [이상 없음],
/// 얼굴·번호판이 덜 가려졌으면 그 자리에 박스를 그려 [더 가리기]를 누른다.
/// 박스를 보내면 워커가 더 가린 뒤 다시 이 화면으로 온다. [이상 없음]을 눌러야 피해자가 장면을 본다.
class StillReviewPage extends ConsumerStatefulWidget {
  const StillReviewPage({super.key, required this.videoId});

  final String videoId;

  @override
  ConsumerState<StillReviewPage> createState() => _StillReviewPageState();
}

class _StillReviewPageState extends ConsumerState<StillReviewPage> {
  /// 한 변이 이보다 짧은 박스(원본 px)는 잘못 누른 것으로 보고 버린다.
  static const _minBoxPx = 4;

  int get _id => int.parse(widget.videoId);
  Api get _api => ref.read(apiProvider);

  String? _viewExpiresAt;
  String? _filename;
  Still? _still;
  Size? _natural;
  bool _stillFailed = false;
  DateTime? _lastStillReload;

  final List<Box> _boxes = [];
  Pt? _dragStart;
  Box? _dragBox;
  String? _error;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _open();
  }

  /// 9번으로 이 화면이 맞는지 본 뒤 10번을 부른다.
  Future<void> _open() async {
    try {
      final me = await ref.read(meProvider.future);
      final d = await _api.video(_id); // 9
      if (!mounted) return;
      if (selectScreen(d, admin: me.isAdmin) != StatusScreen.review) {
        goStatus(context, _id);
        return;
      }
      _viewExpiresAt = d.viewExpiresAt;
      _filename = d.originalFilename;
      await _loadStill();
    } catch (e) {
      _onError(e);
    }
  }

  Future<void> _loadStill() async {
    _lastStillReload = DateTime.now();
    final still = await _api.still(_id); // 10
    final natural = await ref.read(browserProvider).imageNaturalSize(still.imageUrl);
    if (!mounted) return;
    setState(() {
      _still = still;
      _natural ??= natural;
      _stillFailed = _natural == null;
    });
  }

  /// 이미지 URL이 만료됐으면 10번을 다시 불러 새 URL을 받는다 (D-41). 그린 박스는 그대로다.
  void _onImageError() {
    final last = _lastStillReload;
    if (last != null && DateTime.now().difference(last) < const Duration(seconds: 10)) return;
    _loadStill().catchError(_onError);
  }

  void _onError(Object e) {
    if (!mounted) return;
    if (handleCommonError(context, e)) return;
    final code = errorCode(e);
    if (needsStatusReload(code)) {
      goStatus(context, _id, expired: isExpiredCode(code));
    } else if (_still == null) {
      setState(() => _stillFailed = true);
    }
  }

  void _dragEnd() {
    final box = _dragBox;
    setState(() {
      _dragStart = null;
      _dragBox = null;
      if (box == null || box[2] - box[0] < _minBoxPx || box[3] - box[1] < _minBoxPx) return;
      if (_boxes.length >= maxReviewBoxes) {
        _error = '가릴 곳은 $maxReviewBoxes개까지 표시할 수 있습니다.';
        return;
      }
      _boxes.add(box);
      _error = null;
    });
  }

  void _removeBoxes(VoidCallback remove) => setState(() {
    remove();
    _error = null;
  });

  /// 40번. 박스가 없으면 [이상 없음], 있으면 그 자리를 더 가린다.
  Future<void> _submit() async {
    if (_sending) return;
    final pass = _boxes.isEmpty;
    final ok = pass
        ? await confirm(
            context,
            '피해자가 이 장면을 보고 차량과 파손 부위를 입력합니다. 누른 뒤에는 되돌릴 수 없습니다.',
            title: '가려지지 않은 곳이 없나요?',
            okLabel: '이상 없음',
          )
        : await confirm(
            context,
            '한 번 가린 곳은 되돌릴 수 없습니다. 다 가리면 결과를 다시 확인합니다.',
            title: '표시한 ${_boxes.length}곳을 더 가릴까요?',
            okLabel: '더 가리기',
          );
    if (!ok || !mounted || _sending) return;
    setState(() => _sending = true);
    // 백엔드 연결 필요: 40번 정지 장면 검수
    await backendNotice(context, ref, pass ? '이상 없음' : '더 가리기');
    try {
      await _api.reviewStill(_id, stillFrameId: _still!.stillFrameId, boxes: _boxes); // 40
      if (mounted) goStatus(context, _id);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        // 앞 검수에서 보낸 박스 수는 서버만 안다. 합쳐서 한도를 넘으면 422가 온다 (D-460)
        if (errorCode(e) == 'VALIDATION_FAILED') {
          _error = '가릴 곳은 앞서 보낸 것과 합쳐 $maxReviewBoxes개까지입니다. 표시한 곳을 줄여 주세요.';
        }
      });
      _onError(e);
    }
  }

  Future<bool> _confirmLeave() async {
    if (_boxes.isEmpty || _sending) return true;
    return confirm(context, '표시한 곳은 저장되지 않고 사라집니다. 이 화면을 떠날까요?', okLabel: '떠나기', cancelLabel: '계속 검수');
  }

  @override
  Widget build(BuildContext context) {
    final ready = !_stillFailed && _still != null && _natural != null;
    return PageFrame(
      canLeave: _confirmLeave,
      title: ready ? null : (_filename ?? '정지 장면 검수'),
      child: _stillFailed
          ? StateCard(
              icon: Icons.error_outline,
              iconColor: failColor,
              title: '정지 장면을 불러오지 못했습니다.',
              actions: [
                FilledButton(
                  style: largeButtonStyle,
                  onPressed: () {
                    setState(() => _stillFailed = false);
                    _open();
                  },
                  child: const WordText('다시 불러오기'),
                ),
              ],
            )
          : !ready
          ? const Center(child: CircularProgressIndicator())
          : _review(),
    );
  }

  Widget _review() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PageHeading(
        kicker: '정지 장면 검수',
        notes: [?_filename, ...counterpartNote(ref, _id), viewExpiresText(_viewExpiresAt)],
      ),
      const SizedBox(height: 14),
      const PageHeading(title: '가려지지 않은 얼굴·번호판이 있는지 확인해 주세요', titleSize: 36),
      const SizedBox(height: 28),
      LayoutBuilder(
        builder: (context, c) => c.maxWidth >= 900
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 740, child: _canvas()),
                  const SizedBox(width: 28),
                  // 사진 위 도구 줄만큼 내려 사진과 패널의 윗변을 맞춘다
                  Expanded(
                    flex: 432,
                    child: Padding(
                      padding: const EdgeInsets.only(top: stillToolsHeight),
                      child: _panel(),
                    ),
                  ),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [_canvas(), const SizedBox(height: 20), _panel()],
              ),
      ),
    ],
  );

  Widget _canvas() => StillCanvas(
    imageUrl: _still!.imageUrl,
    natural: _natural!,
    drawLabel: '가릴 곳',
    overlay: StillOverlay(reviewBoxes: _boxes, reviewDragBox: _dragBox),
    onImageError: _onImageError,
    onDragStart: (p) {
      if (!_sending) setState(() => _dragStart = p);
    },
    onDragUpdate: (p) {
      final start = _dragStart;
      if (start != null) setState(() => _dragBox = boxFromDrag(start, p));
    },
    onDragEnd: _dragEnd,
  );

  Widget _panel() {
    const body = TextStyle(fontSize: 14, height: 1.6, color: subColor);
    final empty = _boxes.isEmpty;
    return DarkGlass(
      radius: 24,
      padding: const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const WordText('사진을 확대해 구석까지 확인해주세요. 모자이크 처리가 안된 부분을 드래그해 표시합니다.', style: body),
          const SizedBox(height: 10),
          const WordText('사진/가릴 곳을 눌러 움직이거나 선택할 드래그를 고를 수 있습니다.', style: body),
          const SizedBox(height: 20),
          const Divider(height: 1),
          const SizedBox(height: 18),
          Row(
            children: [
              WordText(
                empty ? '표시한 곳이 없습니다' : '더 가릴 곳 ${_boxes.length}개',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: inkColor),
              ),
              const Spacer(),
              if (!empty)
                TextButton(
                  onPressed: _sending ? null : () => _removeBoxes(_boxes.clear),
                  style: TextButton.styleFrom(foregroundColor: pointColor),
                  child: const WordText('모두 지우기'),
                ),
            ],
          ),
          if (!empty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < _boxes.length; i++)
                  _BoxChip(number: i + 1, onRemove: _sending ? null : () => _removeBoxes(() => _boxes.removeAt(i))),
              ],
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 14),
            WordText(_error!, style: const TextStyle(fontSize: 14, color: failColor)),
          ],
          const SizedBox(height: 22),
          // 박스가 있으면 [더 가리기]만 보인다. 표시해 두고 [이상 없음]을 누르는 실수를 막는다
          FilledButton.icon(
            style: largeButtonStyle,
            onPressed: _sending ? null : _submit,
            icon: Icon(empty ? Icons.check_rounded : Icons.blur_on_rounded, size: 20),
            label: WordText(_sending ? '보내는 중입니다' : (empty ? '이상 없음' : '표시한 ${_boxes.length}곳 더 가리기')),
          ),
          const SizedBox(height: 12),
          WordText(
            empty ? '[이상 없음]을 눌러야 피해자가 이 장면을 볼 수 있습니다.' : '다 가리면 결과를 다시 확인한 뒤 [이상 없음]을 누를 수 있습니다.',
            style: const TextStyle(fontSize: 13, height: 1.55, color: noteColor),
          ),
        ],
      ),
    );
  }
}

/// 표시한 곳 하나: 사진 위 번호 + 지우기.
class _BoxChip extends StatelessWidget {
  const _BoxChip({required this.number, required this.onRemove});

  final int number;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: '$number번 지우기',
    child: Material(
      color: Colors.white.withValues(alpha: 0.04),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: lineColor),
      ),
      child: InkWell(
        onTap: onRemove,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              WordText(
                '$number번',
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: inkColor),
              ),
              const Icon(Icons.close_rounded, size: 16, color: subColor),
            ],
          ),
        ),
      ),
    ),
  );
}
