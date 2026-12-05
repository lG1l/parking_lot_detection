import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/api/api.dart';
import '../../core/api/api_error.dart';
import '../../core/format.dart';
import '../../core/models/analysis.dart';
import '../../core/models/video.dart';
import '../../core/session.dart';
import '../../core/widgets/clip_player.dart';
import '../../core/widgets/common.dart';
import '../candidates/completion.dart';
import '../video_status/status_rules.dart';
import '../video_status/video_status_page.dart';

/// 추정 실제 시각 줄 (D-85). 둘 중 하나라도 없으면 null.
String? estimatedTimeText(PinnedIncident p) {
  final start = p.estStartAt;
  final end = p.estEndAt;
  if (start == null || end == null) return null;
  // 같은 날이면 끝은 시각만 (07장 2.9 예: "2026-09-17 03:40:35 ~ 03:41:05")
  final sameDay = formatKstSecond(start).substring(0, 10) == formatKstSecond(end).substring(0, 10);
  final endText = sameDay ? formatKstTime(end) : formatKstSecond(end);
  return '${formatKstSecond(start)} ~ $endText (관리자 입력 기준 추정)';
}

/// 2.9 결과 (고정한 사건 지점 목록). 고정 해제·다운로드 버튼은 없다 (D-40, 불변 조건 8).
/// 피해자 계정은 클립 없이 고정한 시각만 본다 (D-211).
class ResultsPage extends ConsumerStatefulWidget {
  const ResultsPage({super.key, required this.videoId});

  final String videoId;

  @override
  ConsumerState<ResultsPage> createState() => _ResultsPageState();
}

class _ResultsPageState extends ConsumerState<ResultsPage> {
  int get _id => int.parse(widget.videoId);
  Api get _api => ref.read(apiProvider);

  VideoDetail? _detail;
  List<PinnedIncident>? _pins;
  bool _admin = false;
  DateTime? _lastUrlReload;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    try {
      final me = await ref.read(meProvider.future);
      final d = await _api.video(_id); // 9
      if (!mounted) return;
      final screen = selectScreen(d, admin: me.isAdmin);
      if (screen != StatusScreen.results && screen != StatusScreen.exhausted) {
        goStatus(context, _id);
        return;
      }
      // 피해자 계정은 재생 URL 없는 사건 지점 시간만 받는다 (D-210)
      final pins = me.isAdmin ? await _api.pins(_id) : await _api.incidentTimes(_id); // 15 / 25
      if (!mounted) return;
      if (pins.isEmpty) {
        goStatus(context, _id); // exhausted인데 고정이 없으면 완료 화면
        return;
      }
      setState(() {
        _admin = me.isAdmin;
        _detail = d;
        _pins = pins;
      });
    } catch (e) {
      _onError(e);
    }
  }

  void _onError(Object e) {
    if (!mounted || handleCommonError(context, e)) return;
    final code = errorCode(e);
    if (needsStatusReload(code)) goStatus(context, _id, expired: isExpiredCode(code));
  }

  /// 재생 URL이 만료되면 15번을 다시 불러 새 URL로 이어 재생한다 (D-41).
  void _onUrlExpired() {
    final last = _lastUrlReload;
    if (last != null && DateTime.now().difference(last) < const Duration(seconds: 10)) return;
    _lastUrlReload = DateTime.now();
    _api
        .pins(_id)
        .then((pins) {
          if (mounted) setState(() => _pins = pins);
        })
        .catchError(_onError);
  }

  @override
  Widget build(BuildContext context) {
    final d = _detail;
    final pins = _pins;
    return PageFrame(
      // 불러오는 동안은 제목·소제목을 비워 둔다. 임시 제목 "결과"가 보였다가 바뀌지 않게 한다
      eyebrow: d == null ? null : '고정 목록',
      eyebrowNotes: d == null ? const [] : [...counterpartNote(ref, _id), viewExpiresText(d.viewExpiresAt)],
      title: d == null ? null : caseHeading(ref, _id, d.originalFilename).$1,
      titleStrong: d == null ? null : caseHeading(ref, _id, d.originalFilename).$2,
      child: d == null || pins == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _summary(pins.length),
                const SizedBox(height: 20),
                if (d.status == VideoStatus.exhausted && (d.candidateUnavailable ?? 0) > 0) ...[
                  Notice(partialUnavailableMessage(d.candidateUnavailable!)),
                  const SizedBox(height: 16),
                ],
                _grid(pins),
              ],
            ),
    );
  }

  /// 맨 위 요약 띠: 고정 핀 아이콘 · "고정한 장면 N개" · 한 줄 안내.
  Widget _summary(int count) => DarkGlass(
    radius: 20,
    padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
    child: Row(
      children: [
        Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(colors: [pillColor.withValues(alpha: 0.4), pillColor.withValues(alpha: 0.08)]),
            border: Border.all(color: focusLineColor.withValues(alpha: 0.6)),
          ),
          child: const Icon(Icons.push_pin_rounded, size: 22, color: pointColor),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Text.rich(
                TextSpan(
                  children: [
                    const TextSpan(text: '고정한 장면 '),
                    TextSpan(
                      text: '$count',
                      style: const TextStyle(color: pointColor, fontWeight: FontWeight.w800),
                    ),
                    const TextSpan(text: '개'),
                  ],
                ),
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              WordText(
                _admin ? '원본 영상 기준 시간을 경찰에 그대로 전달하면 됩니다.' : '고정된 장면의 시각만 볼 수 있습니다. 장면 영상은 관리자 화면에서 관리자와 함께 확인합니다.',
                style: const TextStyle(fontSize: 14, height: 1.5, color: subColor),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  /// 넓으면 영상 카드 2열, 좁으면 1열 (캔버스 2.9). 피해자 계정은 영상 없이 시각만이라 넓으면 2열 작은 카드다.
  Widget _grid(List<PinnedIncident> pins) {
    const gap = 20.0;
    return LayoutBuilder(
      builder: (context, c) {
        final columns = c.maxWidth >= 720 ? 2 : 1;
        final width = (c.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final (i, p) in pins.indexed)
              RiseIn(
                delay: RiseIn.stagger(i),
                child: SizedBox(width: width, child: _item(i, p)),
              ),
          ],
        );
      },
    );
  }

  /// 장면 카드: 머리(장면 번호 알약 · 고정 표시) · 영상 · "영상 시작부터" 큰 시간 · 추정 실제 시각 (캔버스 2.9).
  Widget _item(int index, PinnedIncident p) {
    final est = estimatedTimeText(p);
    final clipUrl = p.clipUrl;
    // 피해자 계정은 클립 주소를 받지 않는다. 시각만 보인다 (D-211)
    final showClip = _admin && clipUrl != null;
    return DarkGlass(
      radius: 22,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                decoration: BoxDecoration(
                  color: pillColor.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(pillRadius),
                  border: Border.all(color: focusLineColor.withValues(alpha: 0.5)),
                ),
                child: Text(
                  '장면 ${(index + 1).toString().padLeft(2, '0')}',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: pointColor),
                ),
              ),
              const Spacer(),
              const Icon(Icons.push_pin_rounded, size: 16, color: subColor),
              const SizedBox(width: 4),
              const WordText('고정됨', style: TextStyle(fontSize: 12, color: subColor)),
            ],
          ),
          const SizedBox(height: 14),
          if (showClip) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: ClipPlayer(url: clipUrl, onUrlExpired: _onUrlExpired),
            ),
            const SizedBox(height: 16),
          ],
          // 경찰에게 바로 전달할 원본 영상 기준 시간 (07장 2.9)
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(14),
              border: const Border(left: BorderSide(color: focusLineColor, width: 3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                const WordText('영상 시작부터', style: kickerStyle),
                SelectableText(
                  '${formatElapsed(p.startSec)} ~ ${formatElapsed(p.endSec)}',
                  style: TextStyle(
                    fontSize: showClip ? 26 : 34,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                    color: inkColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          if (est != null) ...[
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 6,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 1),
                  child: Icon(Icons.schedule_rounded, size: 15, color: noteColor),
                ),
                Expanded(child: SmallText(est)),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
