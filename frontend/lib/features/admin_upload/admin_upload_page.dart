import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/api/api.dart';
import '../../core/api/api_error.dart';
import '../../core/api/demo_api.dart';
import '../../core/browser/browser.dart';
import '../../core/constants.dart';
import '../../core/session.dart';
import '../../core/widgets/common.dart';
import '../cases/case_link_page.dart';
import 'agreement_text.dart';
import 'upload_rules.dart';

enum _Step { agreement, upload }

/// 2.4 관리자 업로드. 관리자 계정으로 사건 관계자 연결 뒤, 또는 목록의 영상 없는 사건을 눌러 들어온다 (D-204, D-211).
/// 위탁계약 동의 → 파일 업로드 두 단계를 한 화면에서 차례로 바꾼다 (D-147).
class AdminUploadPage extends ConsumerStatefulWidget {
  const AdminUploadPage({super.key, required this.caseId});

  final int caseId;

  @override
  ConsumerState<AdminUploadPage> createState() => _AdminUploadPageState();
}

class _AdminUploadPageState extends ConsumerState<AdminUploadPage> {
  _Step _step = _Step.agreement;

  /// 업로드가 끝내 실패했을 때의 안내. 동의 단계 위에 보이고, 다시 올리면 동의부터 다시 받는다 (07장 2.4).
  String? _failure;

  /// 머리에 보일 피해자 이름 (22번). 못 읽으면 비워 둔다.
  String? _victimName;
  String? _caseName;

  final _checks = {for (final c in agreementChecks) c.$1: false};
  final _bodyScroll = ScrollController();

  PickedFile? _file;
  String? _fileError;
  final _recording = TextEditingController();
  DateTime? _recordingPicked;
  String? _recordingError;

  bool _uploading = false;
  double? _progress;
  bool _warmupSent = false;

  @override
  void initState() {
    super.initState();
    requireAdmin(context, ref);
    _loadCase();
  }

  @override
  void dispose() {
    _bodyScroll.dispose();
    _recording.dispose();
    super.dispose();
  }

  Api get _api => ref.read(apiProvider);

  /// 머리의 "피해자 ○○"만 쓴다. 사건이 없으면 6번이 `CASE_NOT_FOUND`로 알려 준다.
  Future<void> _loadCase() async {
    try {
      final cases = await _api.cases(); // 22
      final found = cases.where((c) => c.id == widget.caseId);
      if (mounted && found.isNotEmpty) {
        setState(() {
          _victimName = found.first.victimName;
          _caseName = found.first.name;
        });
      }
    } catch (_) {
      // 이름 없이 그린다
    }
  }

  /// 녹화 시작 시각을 달력 → 시각 선택창 순서로 고른다. 칸에 직접 치지 않고, 시각 창에서 시·분·초만 친다 (D-242).
  /// 고르면 "YYYY-MM-DD HH:mm:ss"로 칸을 채우고, 6번에 보낼 값은 지금처럼 [parseRecordingStart]가 만든다 (D-85, D-190).
  Future<void> _pickRecording() async {
    final now = DateTime.now();
    final current = _recordingPicked;
    final date = await showDialog<DateTime>(
      context: context,
      builder: (_) => _DateDialog(initial: current ?? now, last: now),
    );
    if (date == null || !mounted) return;
    final time = await showDialog<Duration>(
      context: context,
      builder: (_) => _TimeDialog(
        initial: current == null
            ? Duration.zero
            : Duration(hours: current.hour, minutes: current.minute, seconds: current.second),
      ),
    );
    if (time == null || !mounted) return;
    final picked = DateTime(date.year, date.month, date.day).add(time);
    String two(int n) => n.toString().padLeft(2, '0');
    setState(() {
      _recordingPicked = picked;
      _recording.text =
          '${picked.year}-${two(picked.month)}-${two(picked.day)} ${two(picked.hour)}:${two(picked.minute)}:${two(picked.second)}';
      _recordingError = null;
    });
  }

  void _agree() {
    // 서버를 부르지 않는다. 체크 값은 6번 요청에 함께 싣는다 (D-147)
    setState(() {
      _failure = null;
      _step = _Step.upload;
    });
  }

  Future<void> _pickFile() async {
    final file = await ref.read(browserProvider).pickFile(uploadExtensions);
    if (file == null || !mounted) return;
    setState(() {
      _fileError = checkUploadFile(file.name, file.size);
      _file = _fileError == null ? file : null;
    });
  }

  Future<void> _upload() async {
    final file = _file;
    if (file == null || _uploading) return;
    final (recordingAt, recordingError) = parseRecordingStart(_recording.text, DateTime.now());
    setState(() => _recordingError = recordingError);
    if (recordingError != null) return;

    setState(() => _uploading = true); // 버튼을 바로 막는다
    // 백엔드 연결 필요: 6번 업로드 URL 발급 → S3 PUT → 16번 GPU 켜기 → 7번 완료 알림
    await backendNotice(context, ref, '업로드');
    if (!mounted) return;
    final int videoId;
    final String uploadUrl;
    try {
      (:videoId, :uploadUrl) = await _api.presignUpload(
        widget.caseId,
        // 맥의 풀어 쓴 한글 이름을 완성형으로 보내 목록·검색에서 같은 글자로 다룬다
        filename: composeHangul(file.name),
        sizeBytes: file.size,
        recordingStartedAt: recordingAt,
        agreement: {'version': agreementVersion, ..._checks},
      ); // 6
    } catch (e) {
      _onPresignError(errorCode(e));
      return;
    }

    final browser = ref.read(browserProvider);
    final started = DateTime.now();
    // 데모는 S3가 없어 올린 것으로 본다
    final status = uploadUrl == demoUploadUrl
        ? 200
        : await browser.putFile(
            uploadUrl,
            file,
            headers: const {'If-None-Match': '*'}, // 서명에 들어 있다 (D-100)
            onProgress: (sent, total) {
              if (!mounted) return;
              setState(() => _progress = total > 0 ? sent / total : null);
              final left = remainingUploadTime(sent, total, DateTime.now().difference(started));
              if (!_warmupSent && left != null && left <= warmupThreshold) {
                _warmupSent = true;
                _api.warmup(videoId).catchError((_) {}); // 16, 실패해도 무시 (D-62)
              }
            },
          );
    if (!mounted) return;

    switch (putOutcome(status)) {
      case PutOutcome.ok:
        await _complete(videoId);
      case PutOutcome.rejected:
        _fail('업로드가 거절됐습니다. 다시 올려 주세요.');
      case PutOutcome.forbidden:
        browser.log('S3 PUT 403 — If-None-Match 헤더 누락 여부 확인 (D-100)');
        _fail('업로드할 수 없습니다. 다시 올려 주세요.');
      case PutOutcome.interrupted:
        _fail('업로드가 중단됐습니다. 다시 올려 주세요.');
    }
  }

  void _onPresignError(String code) {
    if (!mounted) return;
    setState(() => _uploading = false);
    if (code == 'AGREEMENT_REQUIRED') {
      // 동의 단계로 돌아간다. 영상 행은 만들어지지 않았다 (D-147)
      showMessage(context, errorMessage(code));
      setState(() {
        _checks.updateAll((_, _) => false);
        _step = _Step.agreement;
      });
    } else if (code == 'UNSUPPORTED_FILE_TYPE' || code == 'FILE_TOO_LARGE') {
      setState(() {
        _fileError = code == 'FILE_TOO_LARGE' ? uploadTooLargeMessage : unsupportedUploadMessage;
        _file = null;
      });
    } else {
      handleCommonError(context, ApiException(0, code)); // CASE_NOT_FOUND면 목록으로
    }
  }

  /// S3가 200을 주면 7번. 500이면 같은 요청을 다시 보낸다 (두 번 불러도 된다, 05장 7번).
  Future<void> _complete(int videoId) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        await _api.completeUpload(videoId); // 7
        if (!mounted) return;
        refreshSession(ref);
        showMessage(context, '업로드가 끝났습니다.');
        redirectTo(context, '/videos/$videoId'); // 영상 상태 화면으로 (07장 2.4)
        return;
      } catch (e) {
        final code = errorCode(e);
        if (code != 'INTERNAL_ERROR' && code != networkErrorCode) break;
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
    if (mounted) {
      setState(() => _uploading = false);
      showMessage(context, errorMessage('INTERNAL_ERROR'));
    }
  }

  /// 업로드가 끊기거나 거절되면 안내를 띄우고 동의 단계로 돌아간다.
  /// 다시 올리면 6번부터 다시 부르므로 동의도 다시 받는다 (07장 2.4, 05장 6번).
  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _failure = message;
      _uploading = false;
      _progress = null;
      _warmupSent = false;
      _file = null;
      _checks.updateAll((_, _) => false);
      _step = _Step.agreement;
    });
  }

  @override
  Widget build(BuildContext context) {
    final failure = _failure;
    final victim = _victimName;
    return PageFrame(
      maxWidth: 1200,
      // "영상 올리기 | 피해자 ○○ | 위탁계약 동의 완료" (D-211). 열람기한은 업로드가 끝난 뒤에 생기므로 넣지 않는다
      eyebrow: '영상 올리기',
      eyebrowNotes: [if (victim != null) '피해자 $victim', if (_step == _Step.upload) '위탁계약 동의 완료'],
      // design_car: 사건 안 화면의 제목은 사건 이름
      title: _caseName ?? 'CCTV 영상 올리기',
      titleStrong: _caseName,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 두 단계 표시: 위탁계약 동의 → 영상 올리기
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: StepBar(steps: const ['위탁계약 동의', '영상 올리기'], current: _step.index),
          ),
          const SizedBox(height: 28),
          if (failure != null) ...[_Message(failure), const SizedBox(height: 16)],
          switch (_step) {
            _Step.agreement => _agreementStep(context),
            _Step.upload => _uploadStep(context),
          },
        ],
      ),
    );
  }

  Widget _agreementStep(BuildContext context) {
    final allChecked = _checks.values.every((v) => v);
    return PageCard(
      padding: const EdgeInsets.symmetric(vertical: 30),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            spacing: 14,
            children: [
              const _IconBadge(Icons.description_rounded),
              Expanded(
                child: WordText(
                  agreementNoticeTitle,
                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          const WordText(agreementNotice, style: TextStyle(fontSize: 15, height: 1.65, color: subColor)),
          const SizedBox(height: 20),
          // 계약서 본문. 포커스를 받으면 방향키로 스크롤된다 (07장 3.5)
          Container(
            height: 320,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.22),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: lineColor),
            ),
            child: Scrollbar(
              controller: _bodyScroll,
              thumbVisibility: true,
              child: SingleChildScrollView(
                controller: _bodyScroll,
                primary: false,
                padding: const EdgeInsets.all(20),
                child: const SelectableText(agreementBody, style: TextStyle(fontSize: 14, height: 1.7)),
              ),
            ),
          ),
          const SizedBox(height: 16),
          // 동의 항목: 체크하면 분홍 테두리 칸으로 켜진다
          for (final (key, label) in agreementChecks)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                decoration: BoxDecoration(
                  color: _checks[key] == true
                      ? pillColor.withValues(alpha: 0.12)
                      : Colors.white.withValues(alpha: 0.03),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: _checks[key] == true ? focusLineColor : lineColor),
                ),
                // 바탕색 상자 위에서도 누를 때 물결이 보이게 투명 Material을 한 겹 둔다
                child: Material(
                  type: MaterialType.transparency,
                  child: CheckboxListTile(
                    value: _checks[key],
                    onChanged: (v) => setState(() => _checks[key] = v ?? false),
                    title: WordText(label, style: const TextStyle(fontSize: 15)),
                    controlAffinity: ListTileControlAffinity.leading,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              onPressed: allChecked ? _agree : null,
              iconAlignment: IconAlignment.end,
              icon: const Icon(Icons.arrow_forward_rounded, size: 18),
              label: const WordText('동의하고 영상 선택하기'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _uploadStep(BuildContext context) {
    final file = _file;
    final progress = _progress;
    const label = kickerStyle;
    final main = PageCard(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 꼭 지킬 것: 옅은 분홍 안내 띠
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: pillColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: focusLineColor.withValues(alpha: 0.45)),
            ),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: [
                Icon(Icons.info_outline_rounded, size: 20, color: pointColor),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      text: '차가 ',
                      children: [
                        TextSpan(
                          text: '이미 주차된 뒤',
                          style: TextStyle(fontWeight: FontWeight.w700, color: pointColor),
                        ),
                        TextSpan(text: '의 장면부터 영상을 잘라서 올려주세요.'),
                      ],
                    ),
                    style: TextStyle(fontSize: 15, height: 1.5),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          const WordText('영상 파일', style: label),
          const SizedBox(height: 8),
          // 파일 고르는 큰 칸: 점선 테두리 안에 아이콘 · 파일 이름 · [파일 선택]. 칸 어디를 눌러도 고른다
          _FileDrop(fileName: file?.name, enabled: !_uploading, onPick: _pickFile),
          if (_fileError != null) ...[
            const SizedBox(height: 8),
            WordText(_fileError!, style: const TextStyle(fontSize: 14, color: failColor)),
          ],
          const SizedBox(height: 26),
          const WordText('녹화 시작 시각 (선택)', style: label),
          const SizedBox(height: 6),
          SizedBox(
            width: 340,
            child: TextField(
              controller: _recording,
              enabled: !_uploading,
              readOnly: true, // 직접 치지 않고 달력·시계로 고른다
              onTap: _pickRecording,
              mouseCursor: SystemMouseCursors.click,
              decoration: InputDecoration(
                hintText: '눌러서 날짜·시각 선택',
                errorText: _recordingError,
                prefixIcon: const Icon(Icons.schedule_rounded, size: 20, color: subColor),
                suffixIcon: _recording.text.isEmpty
                    ? const Icon(Icons.calendar_today_outlined, size: 18)
                    : IconButton(
                        tooltip: '녹화 시작 시각 지우기',
                        icon: const Icon(Icons.close),
                        onPressed: _uploading
                            ? null
                            : () => setState(() {
                                _recording.clear();
                                _recordingPicked = null;
                                _recordingError = null;
                              }),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          const SmallText('영상 첫 장면의 실제 날짜·시각입니다.'),
          if (_uploading) ...[
            const SizedBox(height: 24),
            Row(
              children: [
                WordText(progress == null ? '업로드를 준비하고 있습니다.' : '올리는 중', style: label),
                const Spacer(),
                if (progress != null)
                  WordText(
                    '${(progress * 100).floor()}%',
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: pointColor),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: SizedBox(
                height: 10,
                child: progress == null
                    ? const LinearProgressIndicator(minHeight: 10, backgroundColor: lineColor)
                    : Stack(
                        children: [
                          const Positioned.fill(child: ColoredBox(color: lineColor)),
                          FractionallySizedBox(
                            widthFactor: progress.clamp(0.0, 1.0),
                            child: const DecoratedBox(
                              decoration: BoxDecoration(gradient: LinearGradient(colors: [pillColor, focusLineColor])),
                            ),
                          ),
                        ],
                      ),
              ),
            ),
          ],
          const SizedBox(height: 28),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              onPressed: file == null || _uploading ? null : _upload,
              icon: const Icon(Icons.cloud_upload_rounded, size: 18),
              label: const WordText('업로드'),
            ),
          ),
        ],
      ),
    );
    // 오른쪽: 지금 어디까지 했는지 체크 목록
    final side = PageCard(
      padding: const EdgeInsets.symmetric(vertical: 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const WordText('올리기 순서', style: label),
          const SizedBox(height: 16),
          _CheckItem(
            index: 1,
            title: '영상 파일 고르기',
            text: '.mp4 · .avi · .mkv · .mov',
            done: file != null,
            active: file == null,
          ),
          _CheckItem(
            index: 2,
            title: '시작 시각 적기 (선택)',
            text: '영상 첫 장면의 실제 날짜·시각입니다.',
            done: _recordingPicked != null,
            active: file != null && !_uploading && _recordingPicked == null,
          ),
          _CheckItem(
            index: 3,
            title: '업로드',
            text: '실패 시 같은 사건에 다시 업로드해 주세요.',
            done: false,
            active: _uploading,
            last: true,
          ),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, c) => c.maxWidth < 900
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [main, side])
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 7, child: main),
                const SizedBox(width: 24),
                Expanded(flex: 4, child: side),
              ],
            ),
    );
  }
}

/// 제목 옆 작은 빛 동그라미 아이콘.
class _IconBadge extends StatelessWidget {
  const _IconBadge(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
    width: 44,
    height: 44,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: RadialGradient(colors: [pillColor.withValues(alpha: 0.35), pillColor.withValues(alpha: 0.08)]),
      border: Border.all(color: focusLineColor.withValues(alpha: 0.6)),
    ),
    child: Icon(icon, size: 22, color: pointColor),
  );
}

/// 영상 파일 고르는 큰 칸. 점선 둥근 테두리 안 가운데에 아이콘 · 안내(또는 고른 파일 이름) · [파일 선택].
/// 파일을 고르면 테두리가 분홍으로 켜지고 영상 아이콘과 파일 이름이 보인다.
class _FileDrop extends StatefulWidget {
  const _FileDrop({required this.fileName, required this.enabled, required this.onPick});

  final String? fileName;
  final bool enabled;
  final VoidCallback onPick;

  @override
  State<_FileDrop> createState() => _FileDropState();
}

class _FileDropState extends State<_FileDrop> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final name = widget.fileName;
    final lit = name != null || _hover;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: widget.enabled ? SystemMouseCursors.click : MouseCursor.defer,
      child: GestureDetector(
        onTap: widget.enabled ? widget.onPick : null,
        child: CustomPaint(
          painter: _DashedBorderPainter(color: lit ? focusLineColor : hairColor),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              color: lit ? pillColor.withValues(alpha: 0.08) : Colors.white.withValues(alpha: 0.02),
            ),
            child: Column(
              children: [
                _IconBadge(name == null ? Icons.cloud_upload_rounded : Icons.movie_rounded),
                const SizedBox(height: 12),
                WordText(
                  name ?? '선택한 파일이 없습니다.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: name == null ? FontWeight.w500 : FontWeight.w700,
                    color: name == null ? subColor : inkColor,
                  ),
                ),
                const SizedBox(height: 4),
                const SmallText('.mp4 .avi .mkv .mov'), // 5GB 안내는 넘었을 때 오류로만 보인다 (D-237)
                const SizedBox(height: 14),
                OutlinedButton(
                  onPressed: widget.enabled ? widget.onPick : null,
                  child: WordText(name == null ? '파일 선택' : '다른 파일 선택'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 점선 둥근 테두리 (모서리 18).
class _DashedBorderPainter extends CustomPainter {
  _DashedBorderPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    final path = Path()..addRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(18)));
    for (final metric in path.computeMetrics()) {
      for (double d = 0; d < metric.length; d += 11) {
        canvas.drawPath(metric.extractPath(d, d + 6 > metric.length ? metric.length : d + 6), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter old) => old.color != color;
}

/// 오른쪽 순서 목록 한 줄: 동그라미(끝나면 분홍 체크, 지금 할 차례면 빛나는 고리) + 세로선 + 제목 · 설명.
class _CheckItem extends StatelessWidget {
  const _CheckItem({
    required this.index,
    required this.title,
    required this.text,
    required this.done,
    required this.active,
    this.last = false,
  });

  final int index;
  final String title;
  final String text;
  final bool done;
  final bool active;
  final bool last;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      if (!last)
        Positioned(
          left: 13,
          top: 32,
          bottom: 4,
          child: Container(width: 2, color: done ? focusLineColor.withValues(alpha: 0.7) : lineColor),
        ),
      Padding(
        padding: EdgeInsets.only(bottom: last ? 0 : 18),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 250),
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: done ? pillColor : (active ? pillColor.withValues(alpha: 0.2) : Colors.transparent),
                border: Border.all(color: done || active ? pillColor : hairColor, width: active ? 2 : 1.5),
                boxShadow: active ? [BoxShadow(color: pillColor.withValues(alpha: 0.45), blurRadius: 14)] : null,
              ),
              child: done
                  ? const Icon(Icons.check_rounded, size: 16, color: whiteColor)
                  : WordText(
                      '$index',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: active ? inkColor : noteColor),
                    ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: WordText(
                      title,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                        color: active || done ? inkColor : subColor,
                      ),
                    ),
                  ),
                  WordText(text, style: const TextStyle(fontSize: 13, height: 1.5, color: noteColor)),
                ],
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

/// 업로드 화면 맨 위 오류 안내 상자. 빨강 테두리 (캔버스 2.4).
class _Message extends StatelessWidget {
  const _Message(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
    decoration: BoxDecoration(
      color: const Color(0x1FFF9A9A), // 옅은 빨강 유리
      borderRadius: BorderRadius.circular(cardRadius),
      border: Border.all(color: failColor, width: 1.5),
    ),
    child: WordText(text, style: const TextStyle(fontSize: 15, height: 1.5)),
  );
}

/// 녹화 시작 시각 선택창. 오전/오후는 고르고, 시(1~12) · 분(00~59) · 초(00~59)는 직접 친다 (D-190, D-242).
/// 범위를 넘는 숫자는 칸에 들어가지 않는다. 칸이 비었거나 시가 0이면 [확인]을 막는다.
/// 돌려주는 값은 그날 0시부터 지난 시간이다.
class _TimeDialog extends StatefulWidget {
  const _TimeDialog({required this.initial});

  final Duration initial;

  @override
  State<_TimeDialog> createState() => _TimeDialogState();
}

class _TimeDialogState extends State<_TimeDialog> {
  static String _two(int n) => n.toString().padLeft(2, '0');

  late bool _pm = widget.initial.inHours >= 12;
  late final _hour = TextEditingController(
    text: '${widget.initial.inHours % 12 == 0 ? 12 : widget.initial.inHours % 12}',
  );
  late final _minute = TextEditingController(text: _two(widget.initial.inMinutes % 60));
  late final _second = TextEditingController(text: _two(widget.initial.inSeconds % 60));

  @override
  void dispose() {
    _hour.dispose();
    _minute.dispose();
    _second.dispose();
    super.dispose();
  }

  /// 칸 값. 비었거나 범위 밖이면 null.
  int? _read(TextEditingController c, int min, int max) {
    final v = int.tryParse(c.text);
    return v == null || v < min || v > max ? null : v;
  }

  Duration? get _value {
    final h = _read(_hour, 1, 12);
    final m = _read(_minute, 0, 59);
    final sec = _read(_second, 0, 59);
    if (h == null || m == null || sec == null) return null;
    return Duration(hours: h % 12 + (_pm ? 12 : 0), minutes: m, seconds: sec);
  }

  Widget _label(String text) => WordText(
    text,
    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: subColor),
  );

  Widget _number(String label, TextEditingController c, int max, {required String hint}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      _label(label),
      const SizedBox(height: 4),
      SizedBox(
        width: 64,
        child: TextField(
          controller: c,
          keyboardType: TextInputType.number,
          textAlign: TextAlign.center,
          inputFormatters: [_MaxNumberFormatter(max)],
          decoration: InputDecoration(hintText: hint),
          onChanged: (_) => setState(() {}),
          onTap: () => c.selection = TextSelection(baseOffset: 0, extentOffset: c.text.length),
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final value = _value;
    return AlertDialog(
      title: const WordText('녹화 시작 시각'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          // 네 칸을 한 줄로 (줄바꿈하지 않는다)
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            spacing: 20,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _label('오전/오후'),
                  const SizedBox(height: 4),
                  DropdownButton<bool>(
                    value: _pm,
                    items: const [
                      DropdownMenuItem(value: false, child: WordText('오전')),
                      DropdownMenuItem(value: true, child: WordText('오후')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _pm = v);
                    },
                  ),
                ],
              ),
              _number('시', _hour, 12, hint: '1~12'),
              _number('분', _minute, 59, hint: '00'),
              _number('초', _second, 59, hint: '00'),
            ],
          ),
          if (value == null)
            const WordText('시는 1~12, 분과 초는 00~59 사이로 입력해 주세요.', style: TextStyle(fontSize: 13, color: failColor)),
        ],
      ),
      actions: [
        OutlinedButton(onPressed: () => Navigator.pop(context), child: const WordText('취소')),
        FilledButton(
          onPressed: value == null ? null : () => Navigator.pop(context, value),
          child: const WordText('확인'),
        ),
      ],
    );
  }
}

/// 숫자만, 두 자리까지, [max]를 넘지 않게 받는다. 넘는 입력은 칸에 들어가지 않는다 (D-242).
class _MaxNumberFormatter extends TextInputFormatter {
  _MaxNumberFormatter(this.max);

  final int max;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final text = newValue.text;
    if (text.isEmpty) return newValue;
    if (text.length > 2 || !RegExp(r'^\d+$').hasMatch(text) || int.parse(text) > max) return oldValue;
    return newValue;
  }
}

/// 녹화 시작 날짜 선택창. 왼쪽 큰 날짜 머리와 직접 입력 모드 없이 달력만 둔다 (D-190).
class _DateDialog extends StatefulWidget {
  const _DateDialog({required this.initial, required this.last});

  final DateTime initial;

  /// 고를 수 있는 마지막 날 (오늘).
  final DateTime last;

  @override
  State<_DateDialog> createState() => _DateDialogState();
}

class _DateDialogState extends State<_DateDialog> {
  late DateTime _date = widget.initial;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const WordText('녹화 시작 날짜'),
      content: SizedBox(
        width: 360,
        height: 360, // 달력 6주가 잘리지 않는 높이
        child: CalendarDatePicker(
          initialDate: _date,
          firstDate: DateTime(2000),
          lastDate: widget.last,
          onDateChanged: (d) => setState(() => _date = d),
        ),
      ),
      actions: [
        OutlinedButton(onPressed: () => Navigator.pop(context), child: const WordText('취소')),
        FilledButton(onPressed: () => Navigator.pop(context, _date), child: const WordText('확인')),
      ],
    );
  }
}
