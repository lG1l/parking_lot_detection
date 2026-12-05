import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/api/api.dart';
import '../../core/api/api_error.dart';
import '../../core/constants.dart';
import '../../core/format.dart';
import '../../core/models/analysis.dart';
import '../../core/models/video.dart';
import '../../core/session.dart';
import '../../core/widgets/clip_player.dart';
import '../../core/widgets/common.dart';
import '../video_status/status_rules.dart';
import '../video_status/video_status_page.dart';
import 'batch_rules.dart';

/// 2.7 후보 확인. 두 탭(후보군·파싱 실패)을 묶음 단위로 보고 [찾음]으로 사건 지점을 고정한다.
class CandidatesPage extends ConsumerStatefulWidget {
  const CandidatesPage({super.key, required this.videoId});

  final String videoId;

  @override
  ConsumerState<CandidatesPage> createState() => _CandidatesPageState();
}

class _CandidatesPageState extends ConsumerState<CandidatesPage> {
  int get _id => int.parse(widget.videoId);
  Api get _api => ref.read(apiProvider);

  String? _status;
  String? _viewExpiresAt;
  String? _filename;
  String _tab = CandidateList.main; // 다시 들어오면 [후보] 탭부터 (07장 3.7)
  Batch? _batch;
  Map<String, ListSummary>? _lists;
  Set<int> _pinned = {};
  final Set<int> _pinning = {};
  bool _busy = false;
  Timer? _timer;
  DateTime? _lastUrlReload;

  @override
  void initState() {
    super.initState();
    _open();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// 9번으로 이 화면이 맞는지 보고, 12번(main)과 15번을 부른다.
  Future<void> _open() async {
    try {
      if (!await _loadStatus()) return;
      final results = await Future.wait([_api.batch(_id, list: _tab), _api.pins(_id)]);
      if (!mounted) return;
      _showBatch(results[0] as Batch);
      _setPins(results[1] as List<PinnedIncident>);
    } catch (e) {
      _onError(e);
    }
  }

  /// 9번. 후보 확인 화면이 아니면(피해자 계정 포함) 상태 화면으로 보내고 false.
  Future<bool> _loadStatus() async {
    final me = await ref.read(meProvider.future);
    final d = await _api.video(_id); // 9
    if (!mounted) return false;
    if (selectScreen(d, admin: me.isAdmin) != StatusScreen.candidates) {
      goStatus(context, _id);
      return false;
    }
    setState(() {
      _status = d.status;
      _viewExpiresAt = d.viewExpiresAt;
      _filename = d.originalFilename;
    });
    _schedulePoll();
    return true;
  }

  /// 다음 묶음을 만드는 동안(batch_running) 9번을 주기적으로 불러 ready가 되면 연다.
  void _schedulePoll() {
    _timer?.cancel();
    if (_status != VideoStatus.batchRunning) return;
    _timer = Timer(pollInterval, () async {
      try {
        if (!await _loadStatus()) return;
        if (_status == VideoStatus.ready) await _loadBatch();
      } catch (e) {
        _onError(e);
      }
    });
  }

  /// 탭별 마지막 묶음 크기(카드 + 열람 불가). 탭의 전체 후보 수를 셀 때 쓴다 (C-20).
  final _latestSizes = <String, int>{};
  final _sizing = <String>{}; // 크기를 알려고 12번을 부르는 중인 탭

  void _rememberSize(Batch b) {
    if (b.batchNo == b.lists[b.list]?.latestBatchNo) _latestSizes[b.list] = b.candidates.length + b.unavailable;
  }

  /// 보지 않는 탭의 마지막 묶음 크기를 모르면 12번으로 한 번 받아 둔다. 화면은 바꾸지 않는다.
  void _sizeOtherTabs(Map<String, ListSummary> lists) {
    for (final t in [CandidateList.main, CandidateList.parseFailed]) {
      final l = lists[t];
      if (l == null || l.total != null || l.latestBatchNo == null || _latestSizes.containsKey(t) || !_sizing.add(t)) {
        continue;
      }
      _api
          .batch(_id, list: t) // 12. 마지막 묶음 조회는 서버 상태를 바꾸지 않는다 (D-79)
          .then((b) {
            if (mounted) setState(() => _rememberSize(b));
          })
          .catchError((_) {})
          .whenComplete(() => _sizing.remove(t));
    }
  }

  void _showBatch(Batch b) {
    final prev = _batch;
    final moved = prev != null && (prev.batchNo != b.batchNo || prev.list != b.list);
    setState(() {
      _batch = b;
      _tab = b.list;
      _lists = b.lists;
      _rememberSize(b);
    });
    _sizeOtherTabs(b.lists);
    // 다른 묶음·탭으로 넘어가면 맨 위(첫 영상)부터 보이게 화면을 올린다. 같은 묶음을 다시 그릴 때는 그대로 둔다.
    if (moved) WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToTop());
  }

  /// 화면 전체 스크롤(D-327)을 맨 위로. 스크롤은 PageFrame 안에 있어 본문 안쪽 context로 찾는다.
  final _bodyKey = GlobalKey();
  void _scrollToTop() {
    final ctx = _bodyKey.currentContext;
    if (ctx == null) return;
    final position = Scrollable.maybeOf(ctx)?.position;
    if (position != null && position.pixels > 0) position.jumpTo(0);
  }

  void _setPins(List<PinnedIncident> pins) =>
      setState(() => _pinned = pins.map((p) => p.candidateClipId).nonNulls.toSet());

  Future<void> _loadBatch({String? list, int? batchNo}) async {
    final b = await _api.batch(_id, list: list ?? _tab, batchNo: batchNo); // 12
    if (mounted) _showBatch(b);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      _onError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _onError(Object e) {
    if (!mounted) return;
    if (handleCommonError(context, e)) return;
    final code = errorCode(e);
    switch (code) {
      case 'CLIP_NOT_FOUND' || 'NO_PINNED_INCIDENTS':
        _loadBatch().catchError(_onError); // 12번을 다시 불러 그린다
      case 'VALIDATION_FAILED':
        _tab = CandidateList.main;
        _api.batch(_id).then(_showBatch).catchError(_onError); // 쿼리 없이 다시
      case _ when needsStatusReload(code):
        goStatus(context, _id, expired: isExpiredCode(code));
    }
  }

  /// 재생 URL이 만료되면 보던 묶음을 다시 불러 새 URL을 받는다 (D-41). 연달아 부르지 않는다.
  void _onUrlExpired() {
    final last = _lastUrlReload;
    if (last != null && DateTime.now().difference(last) < const Duration(seconds: 10)) return;
    _lastUrlReload = DateTime.now();
    final b = _batch;
    if (b != null) _loadBatch(batchNo: b.batchNo).catchError(_onError);
  }

  Future<void> _pin(CandidateClip c) async {
    // 확인창 없이 바로 고정한다. [확인 끝내기] 전까지 [고정 해제]로 풀 수 있다 (D-190)
    // 백엔드 연결 필요: 14번 사건 지점 고정
    await backendNotice(context, ref, '찾음');
    setState(() => _pinning.add(c.candidateClipId));
    try {
      _setPins(await _api.pin(_id, c.candidateClipId)); // 14, 응답이 곧 고정 목록
    } catch (e) {
      _onError(e);
    } finally {
      if (mounted) setState(() => _pinning.remove(c.candidateClipId));
    }
  }

  Future<void> _unpin(CandidateClip c) async {
    // 확인창 없이 바로 해제한다. [확인 끝내기] 전까지 다시 [찾음]을 누를 수 있다 (D-190)
    // 백엔드 연결 필요: 20번 사건 지점 고정 해제
    await backendNotice(context, ref, '고정 해제');
    setState(() => _pinning.add(c.candidateClipId));
    try {
      _setPins(await _api.unpin(_id, c.candidateClipId)); // 20, 응답이 곧 남은 고정 목록
    } catch (e) {
      _onError(e);
    } finally {
      if (mounted) setState(() => _pinning.remove(c.candidateClipId));
    }
  }

  /// 마지막 페이지의 [확인 끝내기]: 확인창을 띄운 뒤 13번으로 이 탭의 마지막 묶음을 넘긴다 (D-190).
  /// 다른 탭도 끝났으면 영상 전체가 끝나(exhausted) 완료 또는 결과 화면으로 간다.
  /// 다른 탭에 후보가 남았으면 이 탭만 끝나고, 이 페이지에 "모두 확인했습니다" 안내가 뜬다.
  Future<void> _endTab() async {
    if (await _confirmEnd() && mounted) await _fetchNext();
  }

  /// [확인 끝내기]의 확인창. 어느 탭에서 누르든, 이 탭만 끝나든 영상 전체가 끝나든 같다.
  /// 되돌릴 수 없다는 첫 줄만 빨간 글씨다.
  /// 맨 위에 지금 고정한 장면 수를 보인다.
  Future<bool> _confirmEnd() => confirm(
    context,
    '고정한 장면 ${_pinned.length}개\n종료 시 다시 선택할 수 없습니다.\n후보, 점수 미산출 모두 확인해 보시는 것을 권장드립니다.',
    title: '확인을 종료할까요?',
    okLabel: '끝내기',
    content: Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '고정한 장면 ${_pinned.length}개\n',
            style: const TextStyle(fontWeight: FontWeight.w600, color: inkColor),
          ),
          const TextSpan(
            text: '종료 시 다시 선택할 수 없습니다.',
            style: TextStyle(color: dangerColor, fontWeight: FontWeight.w600),
          ),
          const TextSpan(text: '\n후보, 점수 미산출 모두 확인해 보시는 것을 권장드립니다.'),
        ],
      ),
    ),
  );

  /// 두 탭이 모두 끝났는데 ready일 때의 [다음 ▶]. 확인창 뒤 13번으로 끝낸다 (D-203, 07장 2.7).
  Future<void> _endAll() async {
    final ok = await confirm(context, '마지막 묶음입니다. 넘기면 후보 확인이 끝나고 더는 [찾음]을 누를 수 없습니다.', okLabel: '넘기기');
    if (ok && mounted) await _fetchNext();
  }

  Future<void> _fetchNext() async {
    final b = _batch!;
    // 백엔드 연결 필요: 13번 다음 묶음 받기
    await backendNotice(context, ref, '다음 묶음 받기');
    await _run(() async {
      final r = await _api.nextBatch(_id, _tab, b.batchNo); // 13
      if (!mounted) return;
      setState(() {
        _status = r.status;
        _lists = r.lists;
      });
      switch (r.status) {
        case VideoStatus.ready:
          await _loadBatch();
        case VideoStatus.batchRunning:
          _schedulePoll();
        default:
          goStatus(context, _id, agreed: true); // exhausted → 완료 또는 결과 화면. 안내창은 이미 거쳤다 (D-226)
      }
    });
  }

  Future<void> _finish() async {
    if (!await _confirmEnd()) return;
    if (!mounted) return;
    // 백엔드 연결 필요: 17번 확인 끝내기
    await backendNotice(context, ref, '확인 끝내기');
    await _run(() async {
      await _api.finish(_id); // 17
      if (mounted) redirectTo(context, '/videos/$_id/results');
    });
  }

  void _switchTab(String tab) {
    if (tab == _tab) return;
    _run(() => _loadBatch(list: tab)); // 탭을 바꿀 때는 12번만 (07장 2.7)
  }

  @override
  Widget build(BuildContext context) {
    final batch = _batch;
    return PageFrame(
      eyebrow: '후보 확인',
      // 제목 위 작은 글자에 피해자와 열람기한 (캔버스 2.7)
      eyebrowNotes: _filename == null ? const [] : [...counterpartNote(ref, _id), viewExpiresText(_viewExpiresAt)],
      title: _filename == null ? '후보 확인' : caseHeading(ref, _id, _filename).$1,
      titleStrong: _filename == null ? null : caseHeading(ref, _id, _filename).$2,
      // 창 크기와 상관없이 화면 전체를 함께 스크롤한다(scrollBody 기본값). 영상 목록만 따로 스크롤하지 않는다 (D-327)
      child: batch == null ? const Center(child: CircularProgressIndicator()) : _body(context, batch),
    );
  }

  Widget _body(BuildContext context, Batch batch) {
    final lists = _lists!;
    final tab = lists[_tab]!;
    final doneMessage = tabDoneMessage(lists, _tab);
    final other = CandidateList.other(_tab);
    // 묶음의 영상(최대 10개)과 탭을 다 봤을 때 안내
    final clips = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _grid(batch.candidates),
        if (doneMessage != null && batch.batchNo == lists[_tab]!.latestBatchNo) ...[
          const SizedBox(height: 12),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              SmallText(doneMessage),
              if (tabEnabled(lists, other))
                TextButton(onPressed: () => _switchTab(other), child: const WordText('다른 탭 보기')),
            ],
          ),
        ],
      ],
    );
    return Column(
      key: _bodyKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _tabs(lists, unavailableLabel(lists)),
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 1),
              child: Icon(Icons.info_outline_rounded, size: 17, color: noteColor),
            ),
            Expanded(
              child: WordText(
                _tab == CandidateList.main
                    ? '점수(0~100)는 차량 접촉 근거가 얼마나 뚜렷한지를 나타내며, 사고가 났을 확률이 아닙니다.'
                    : 'AI 답변 형식이 맞지 않아 3번 다시 불러도 점수를 읽지 못한 후보를 모았습니다. 사건 가능성이 낮다는 뜻은 아닙니다.',
                style: const TextStyle(fontSize: 14, height: 1.5, color: subColor),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        if (_status == VideoStatus.batchRunning) ...[
          // 묶음 만드는 중 안내 띠 (캔버스 2.7 CandBatch)
          DarkGlass(
            radius: 16,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            child: const Row(
              children: [
                SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
                SizedBox(width: 12),
                Expanded(
                  child: WordText(
                    '다음 영상 묶음을 비식별화하는 중입니다. 끝나면 자동으로 열립니다. 그동안 [◀ 이전]으로 앞 묶음을 다시 보고 [찾음]을 누를 수 있습니다.',
                    style: TextStyle(fontSize: 15, height: 1.6, color: subColor),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],
        clips,
        const SizedBox(height: 20),
        // 아래 묶음 이동 막대 (유리). 열람기한은 제목 위로 옮겼다 (캔버스 2.7)
        DarkGlass(
          radius: 22,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          child: Align(
            alignment: isNarrow(context) ? Alignment.centerLeft : Alignment.centerRight,
            child: _navigation(batch, tab),
          ),
        ),
      ],
    );
  }

  /// 탭 두 개 (캔버스 2.7). design_car: 유리 알약 안에 두 칸, 고른 칸은 분홍으로 채운다.
  /// 영상에 열람 불가 후보가 있으면 어느 묶음에서든 탭 옆에 "볼 수 없는 후보 N"을 누를 수 없는 연한 글자로 둔다.
  Widget _tabs(Map<String, ListSummary> lists, String? unavailable) {
    Widget tabButton(String t) {
      final selected = t == _tab;
      final enabled = tabEnabled(lists, t);
      return Semantics(
        selected: selected,
        button: true,
        child: Material(
          color: selected ? pillColor : Colors.transparent,
          borderRadius: BorderRadius.circular(pillRadius),
          child: InkWell(
            onTap: enabled && !_busy ? () => _switchTab(t) : null,
            borderRadius: BorderRadius.circular(pillRadius),
            child: Container(
              constraints: const BoxConstraints(minHeight: 40),
              padding: const EdgeInsets.symmetric(horizontal: 18),
              alignment: Alignment.center,
              child: WordText(
                tabLabel(lists, t, latestSizes: _latestSizes),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: selected ? whiteColor : (enabled ? subColor : progressColor),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Wrap(
      spacing: 14,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        DarkGlass(
          radius: pillRadius,
          padding: const EdgeInsets.all(4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              for (final t in [CandidateList.main, CandidateList.parseFailed]) tabButton(t),
            ],
          ),
        ),
        if (unavailable != null)
          // 누를 수 없다. 마우스를 올리면 왜 볼 수 없는지 알려 준다
          Tooltip(
            message: unavailableTooltip,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                const Icon(Icons.visibility_off_outlined, size: 16, color: progressColor),
                WordText(
                  unavailable,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: progressColor),
                ),
              ],
            ),
          ),
      ],
    );
  }

  /// 넓으면 2열, 좁아지면 1열.
  Widget _grid(List<CandidateClip> candidates) {
    const gap = 20.0;
    return LayoutBuilder(
      builder: (context, c) {
        final columns = c.maxWidth >= 560 ? 2 : 1; // 넓어도 2열까지
        final width = (c.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: 20,
          children: [
            for (final (i, clip) in candidates.indexed)
              RiseIn(
                // 묶음이 바뀌면 카드가 다시 차례로 떠오른다
                key: ValueKey(clip.candidateClipId),
                delay: RiseIn.stagger(i),
                child: SizedBox(width: width, child: _candidateCard(clip)),
              ),
          ],
        );
      },
    );
  }

  /// 후보 카드 (유리): 머리(점수 고리 · 구간 시간 · 확정됨) · 영상 · 아래 [찾음]/[고정 해제].
  /// 고정한 카드는 분홍 테두리로 빛난다.
  Widget _candidateCard(CandidateClip c) {
    final pinned = _pinned.contains(c.candidateClipId);
    final score = c.vlmScore;
    final busy = _pinning.contains(c.candidateClipId);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        boxShadow: pinned ? [BoxShadow(color: pillColor.withValues(alpha: 0.35), blurRadius: 24)] : null,
      ),
      child: DarkGlass(
        radius: 22,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                // 순위 대신 점수만 (D-190). 점수 미산출 탭은 "-"
                _ScoreRing(score: score),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 2,
                    children: [
                      WordText('점수: ${score == null ? '-' : score.round()}', style: kickerStyle),
                      Row(
                        spacing: 5,
                        children: [
                          const Icon(Icons.schedule_rounded, size: 15, color: subColor),
                          Flexible(
                            child: Text(
                              '${formatElapsed(c.startSec)} ~ ${formatElapsed(c.endSec)}',
                              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (pinned)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(color: pillColor, borderRadius: BorderRadius.circular(pillRadius)),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 4,
                      children: [
                        Icon(Icons.push_pin_rounded, size: 13, color: whiteColor),
                        WordText(
                          '확정됨',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: whiteColor),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: ClipPlayer(url: c.clipUrl, onUrlExpired: _onUrlExpired),
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerRight,
              child: pinned
                  ? OutlinedButton.icon(
                      onPressed: busy ? null : () => _unpin(c),
                      icon: const Icon(Icons.close_rounded, size: 17),
                      label: const WordText('고정 해제'),
                    )
                  : FilledButton.icon(
                      onPressed: busy ? null : () => _pin(c),
                      icon: const Icon(Icons.push_pin_rounded, size: 17),
                      label: const WordText('찾음'),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// 아래 오른쪽 줄: 남은 후보 · [◀ 이전] · 묶음 n / m · [다음 ▶] · [확인 끝내기] (캔버스 2.7).
  Widget _navigation(Batch batch, ListSummary tab) {
    final latest = tab.latestBatchNo ?? batch.batchNo;
    final lastPage = isLastPage(batch, tab, _status!);
    final otherDone = _lists![CandidateList.other(_tab)]!.done;
    final showFetch = canFetchNext(batch, tab, _status!, otherDone: otherDone) && !lastPage;
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 14,
      runSpacing: 8,
      children: [
        SmallText('남은 후보 ${tab.remaining}건'),
        OutlinedButton(
          onPressed: _busy || batch.batchNo <= 1 ? null : () => _run(() => _loadBatch(batchNo: batch.batchNo - 1)),
          child: const _ArrowLabel('이전', next: false),
        ),
        WordText(
          '묶음 ${batch.batchNo} / ${totalBatches(tab, batch.batchNo)}',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        if (showFetch)
          // 이름은 [다음 ▶]과 같다. 받은 묶음이 끝이면 13번으로 새 묶음을 받는다 (D-190)
          OutlinedButton(
            onPressed: _busy ? null : (tab.done ? _endAll : _fetchNext),
            child: const _ArrowLabel('다음', next: true),
          )
        else
          OutlinedButton(
            onPressed: _busy || batch.batchNo >= latest
                ? null
                : () => _run(() => _loadBatch(batchNo: batch.batchNo + 1)),
            child: const _ArrowLabel('다음', next: true),
          ),
        // [확인 끝내기]는 늘 보인다 (D-190). 마지막 페이지면 이 탭을 끝내고(13번),
        // 그 전에는 고정이 1개 이상일 때 영상 전체를 끝낸다(17번). 둘 다 아니면 막는다.
        Tooltip(
          message: lastPage || _pinned.isNotEmpty ? '' : '장면을 고정했거나 마지막 묶음까지 보면 누를 수 있습니다',
          child: FilledButton(
            onPressed: _busy
                ? null
                : lastPage
                ? _endTab
                : _pinned.isNotEmpty
                ? _finish
                : null,
            child: const WordText('확인 끝내기'),
          ),
        ),
      ],
    );
  }
}

/// [◀ 이전]·[다음 ▶] 버튼 글자. ◀▶ 글자는 브라우저가 이모지로 그려 버리므로 같은 모양의 아이콘을 붙인다.
class _ArrowLabel extends StatelessWidget {
  const _ArrowLabel(this.label, {required this.next});

  final String label;
  final bool next;

  @override
  Widget build(BuildContext context) {
    final arrow = RotatedBox(quarterTurns: next ? 0 : 2, child: const Icon(Icons.play_arrow, size: 16));
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: next ? [WordText(label), arrow] : [arrow, WordText(label)],
    );
  }
}

/// 점수 고리: 둘레가 점수(0~100)만큼 분홍으로 차고 가운데에 숫자. 점수가 없으면 "-"와 빈 고리.
class _ScoreRing extends StatelessWidget {
  const _ScoreRing({required this.score});

  final double? score;

  @override
  Widget build(BuildContext context) {
    final v = ((score ?? 0) / 100).clamp(0.0, 1.0);
    return ExcludeSemantics(
      child: SizedBox(
        width: 52,
        height: 52,
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: v),
          duration: const Duration(milliseconds: 900),
          curve: Curves.easeOutCubic,
          builder: (context, t, _) => CustomPaint(
            painter: _RingPainter(t),
            child: Center(
              child: Text(
                score == null ? '-' : '${score!.round()}',
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.value);

  final double value;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(3);
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..color = lineColor;
    canvas.drawArc(rect, 0, 6.283185307179586, false, track);
    if (value <= 0) return;
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..shader = const SweepGradient(
        colors: [pillColor, focusLineColor, pillColor],
        transform: GradientRotation(-1.5707963267948966),
      ).createShader(rect);
    canvas.drawArc(rect, -1.5707963267948966, 6.283185307179586 * value, false, arc);
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.value != value;
}
