import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/api/api.dart';
import '../../core/format.dart';
import '../../core/models/account.dart';
import '../../core/models/video.dart';
import '../../core/session.dart';
import '../../core/widgets/common.dart';
import '../cases/case_link_page.dart' show caseNameEmptyMessage, caseNameMaxLength;

const _deleteColumnWidth = 48.0;
const _badgeWidth = 128.0;

/// 왼쪽 배지 · 가운데 제목 · 오른쪽 열람기한을 한 줄에 펼칠 최소 창 폭.
/// 이보다 좁으면 배지를 위에, 열람기한을 제목 아래에 접어 보인다.
const _wideRowMinWidth = 720.0;

bool _folded(BuildContext context) => MediaQuery.sizeOf(context).width < _wideRowMinWidth;

/// 위쪽 필터 칩. 상태 묶음(StatusGroup)으로 거른다. null은 [전체].
const _filterLabels = {
  StatusGroup.todo: '할 일',
  StatusGroup.waiting: '진행 중',
  StatusGroup.problem: '문제 발생',
  StatusGroup.done: '완료',
  StatusGroup.ended: '종료됨',
};

/// 목록 한 줄. 영상이거나, 영상을 아직 올리지 않은 사건이다 (D-211, D-226).
class ListRow {
  ListRow.video(VideoSummary this.video, this.videoCase);
  ListRow.emptyCase(VideoCase this.videoCase) : video = null;

  final VideoSummary? video;
  final VideoCase? videoCase;

  /// 보이는 사건 이름. 이름이 없는 사건(지금 백엔드)은 영상 파일 이름, 그것도 없으면 "—" (캔버스, D-237).
  String get name => videoCase?.name ?? video?.originalFilename ?? '—';

  /// 피해자가 아직 초대를 수락하지 않은 사건의 줄 (D-233). 관리자 목록에서만 "수락 대기 중"으로 보인다.
  bool get pending => videoCase?.pending ?? false;

  /// 업로드 날짜. 영상 없는 사건은 연결한 날로 놓는다.
  String? get uploadedAt => video?.createdAt ?? videoCase?.createdAt;

  /// 필터 칩에서 쓰는 상태 묶음. 수락 대기·피해자의 업로드 대기는 기다림, 관리자의 업로드 필요는 할 일이다.
  StatusGroup group({required bool admin}) {
    final v = video;
    if (pending) return StatusGroup.waiting;
    if (v == null) return admin ? StatusGroup.todo : StatusGroup.waiting;
    return v.listGroup(admin: admin);
  }
}

/// 검색. 보이는 사건 이름에 [query]가 들어 있는 줄만 남긴다. 대소문자와 앞뒤 공백은 가리지 않는다 (D-237).
List<ListRow> searchRows(List<ListRow> rows, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return rows;
  return [
    for (final r in rows)
      if (r.name.toLowerCase().contains(q)) r,
  ];
}

/// 줄 순서. 보이는 사건 이름 오름차순(대소문자 무시) 하나로 고정하고, 표 머리로 정렬하지 않는다 (D-469).
/// 이름이 같으면 업로드 날짜 최신순, 그것도 같으면 받은 순서를 지킨다.
/// Dart의 List.sort는 안정 정렬이 아니라서 원래 위치를 함께 비교한다.
List<ListRow> orderRows(List<ListRow> rows) {
  final indexed = rows.indexed.toList()
    ..sort((a, b) {
      final n = a.$2.name.toLowerCase().compareTo(b.$2.name.toLowerCase());
      if (n != 0) return n;
      final c = (b.$2.uploadedAt ?? '').compareTo(a.$2.uploadedAt ?? '');
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  return [for (final e in indexed) e.$2];
}

/// 2.2 사건 목록. 언제든 돌아오는 중심 화면이다 (D-110, D-111).
/// 8번·22번은 열 때와 이름 수정·삭제 뒤에만 부른다. 주기적으로 부르지 않고 [새로고침]도 없다 (D-237).
class VideoListPage extends ConsumerStatefulWidget {
  const VideoListPage({super.key});

  @override
  ConsumerState<VideoListPage> createState() => _VideoListPageState();
}

class _VideoListPageState extends ConsumerState<VideoListPage> {
  List<VideoSummary>? _videos;
  List<VideoCase> _cases = [];
  final _search = TextEditingController();
  final _busyCases = <int>{}; // 이름 수정·삭제를 보내는 중인 사건. 다시 누르지 못하게 막는다
  StatusGroup? _filter; // 위쪽 필터 칩. null은 [전체]

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final api = ref.read(apiProvider);
    try {
      // 8번과 22번을 함께 불러 첫 화면이 뜨는 시간을 줄인다. 22번은 못 읽으면 상대 이름 칸만 비운다
      final casesFuture = api.cases().catchError((_) => <VideoCase>[]);
      final videos = await api.videos(); // 8
      final cases = await casesFuture; // 22
      refreshSession(ref);
      if (mounted) {
        setState(() {
          _videos = videos;
          _cases = cases;
        });
      }
    } catch (e) {
      if (mounted) handleCommonError(context, e);
    }
  }

  List<ListRow> _rows(List<VideoSummary> videos, bool admin) {
    final byId = {for (final c in _cases) c.id: c};
    final withVideo = {for (final v in videos) v.caseId};
    final rows = [
      for (final v in videos) ListRow.video(v, byId[v.caseId]),
      // 연결만 하고 영상이 없는 사건. 관리자는 눌러 업로드 화면으로 가고, 피해자는 "업로드 중"으로 본다 (D-211, D-226)
      for (final c in _cases)
        if (!withVideo.contains(c.id)) ListRow.emptyCase(c),
    ];
    // 피해자는 수락 전 사건의 줄을 보지 않는다. 서버가 늦게 반영돼도 화면에서 거른다 (D-233)
    return admin
        ? rows
        : [
            for (final r in rows)
              if (!r.pending) r,
          ];
  }

  /// 사건 이름 수정 (27번, D-237). 두 계정 모두 할 수 있고, 내 쪽 이름만 바뀐다 (D-240).
  Future<void> _rename(VideoCase c) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _RenameDialog(initial: c.name ?? ''),
    );
    if (name == null || !mounted) return;
    setState(() => _busyCases.add(c.id));
    try {
      // 백엔드 연결 필요: 27번 사건 이름 수정
      await backendNotice(context, ref, '저장');
      await ref.read(apiProvider).renameCase(c.id, name); // 27
      if (!mounted) return;
      showMessage(context, '사건 이름을 바꿨습니다.');
      await _load();
    } catch (e) {
      if (mounted) handleCommonError(context, e);
    } finally {
      if (mounted) setState(() => _busyCases.remove(c.id));
    }
  }

  /// 사건 삭제 (28번, D-237). 확인창을 거친다. 내 목록에서만 숨기고 상대 계정에는 그대로 보인다 (D-239).
  Future<void> _delete(ListRow r) async {
    final c = r.videoCase!;
    final ok = await confirm(
      context,
      '‘${r.name}’ 사건과 이 사건의 영상이 내 목록에서 사라집니다. 상대 계정에는 그대로 보입니다. 되돌릴 수 없습니다.',
      title: '사건을 삭제할까요?',
      okLabel: '삭제',
    );
    if (!ok || !mounted) return;
    setState(() => _busyCases.add(c.id));
    try {
      // 백엔드 연결 필요: 28번 사건 삭제
      await backendNotice(context, ref, '삭제');
      await ref.read(apiProvider).deleteCase(c.id); // 28
      if (!mounted) return;
      showMessage(context, '사건을 삭제했습니다.');
      await _load();
    } catch (e) {
      if (mounted) handleCommonError(context, e);
    } finally {
      if (mounted) setState(() => _busyCases.remove(c.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final videos = _videos;
    final me = ref.watch(meProvider).value;
    final admin = me?.isAdmin ?? false;
    final all = videos == null || me == null ? null : _rows(videos, admin);
    final query = _search.text.trim();
    // 칩마다 줄 수. 0건인 칩은 보이지 않고, 고른 칩이 0건이 되면 [전체]로 돌아간다
    final counts = <StatusGroup, int>{};
    for (final r in all ?? const <ListRow>[]) {
      counts.update(r.group(admin: admin), (n) => n + 1, ifAbsent: () => 1);
    }
    final filter = counts.containsKey(_filter) ? _filter : null;
    final rows = all == null
        ? null
        : searchRows([
            for (final r in all)
              if (filter == null || r.group(admin: admin) == filter) r,
          ], query);
    return PageFrame(
      current: NavItem.videos,
      // 불러오는 동안 "사건 목록"을 잠깐 보였다가 "사건 N건"으로 바뀌지 않게, 제목 자리만 비워 둔다
      title: rows == null ? ' ' : (query.isEmpty ? '사건 ${rows.length}건' : '검색 결과 ${rows.length}건'),
      rollingNumber: true, // 건수는 숫자가 굴러가며 바뀐다
      child: rows == null
          ? const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            )
          : all!.isEmpty
          ? _EmptyNote(
              title: admin ? '아직 사건이 없습니다' : '아직 올라온 영상이 없습니다',
              messages: [
                admin ? '상단의 [사건 관계자 연결]에서 피해자 계정을 연결해 주세요.' : '주차장 관리자에게 문의해 주세요.',
                if (admin) '연결하면 사건이 만들어지고, 그 사건에 CCTV 영상을 올릴 수 있습니다.',
              ],
              action: admin
                  ? FilledButton(onPressed: () => context.go('/cases/new'), child: const WordText('사건 관계자 연결'))
                  : null,
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 10),
                // 사건이 하나도 없으면 칩·검색칸을 두지 않는다 (캔버스 2.2 비었을 때)
                // 왼쪽 필터 칩, 오른쪽 끝에 작은 검색칸. 좁으면 검색칸이 칩 아래 오른쪽으로 내려간다
                Builder(
                  builder: (context) {
                    final chips = Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _FilterChip(label: '전체', selected: filter == null, onTap: () => setState(() => _filter = null)),
                        for (final MapEntry(key: g, value: label) in _filterLabels.entries)
                          if (counts.containsKey(g))
                            _FilterChip(
                              label: '$label ${counts[g]}',
                              selected: filter == g,
                              onTap: () => setState(() => _filter = g),
                            ),
                      ],
                    );
                    final search = RiseIn(
                      delay: const Duration(milliseconds: 60),
                      child: SizedBox(
                        width: 320,
                        child: _SearchBar(controller: _search, onChanged: () => setState(() {})),
                      ),
                    );
                    return isNarrow(context)
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            spacing: 12,
                            children: [
                              Align(alignment: Alignment.centerLeft, child: chips),
                              search,
                            ],
                          )
                        : Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(child: chips),
                              const SizedBox(width: 16),
                              search,
                            ],
                          );
                  },
                ),
                const SizedBox(height: 28),
                if (rows.isEmpty)
                  _EmptyNote(title: '검색 결과가 없습니다', messages: ['‘$query’와 일치하는 사건 이름이 없습니다.\n이름을 다시 확인해 주세요.'])
                else
                  _ListCard(
                    rows: [
                      // 줄마다 조금씩 늦게 떠올라 차례로 쌓이듯 보인다
                      for (final (i, r) in orderRows(rows).indexed)
                        RiseIn(
                          delay: RiseIn.stagger(i),
                          child: _VideoRow(
                            r,
                            admin: admin,
                            onTap: _onTap(r, admin),
                            onRename: _actionsOf(r) ? () => _rename(r.videoCase!) : null,
                            onDelete: _actionsOf(r) ? () => _delete(r) : null,
                          ),
                        ),
                    ],
                  ),
              ],
            ),
    );
  }

  /// 사건을 아는 줄만 이름 수정·삭제를 할 수 있다. 보내는 중이면 막는다.
  bool _actionsOf(ListRow r) {
    final c = r.videoCase;
    return c != null && !_busyCases.contains(c.id);
  }

  /// 누르면 갈 곳. 관리자가 올리는 중인 영상은 열 것이 없어 누를 수 없다 (캔버스).
  VoidCallback? _onTap(ListRow r, bool admin) {
    final v = r.video;
    // 영상이 없는 사건: 관리자는 업로드 화면, 피해자는 업로드 대기 화면 (D-312)
    if (v == null) {
      final caseId = r.videoCase!.id;
      return admin ? () => context.go('/cases/$caseId/upload') : () => context.go('/cases/$caseId/waiting');
    }
    if (admin && v.status == VideoStatus.uploading && !v.maskedDeleted) return null;
    // 피해자의 "확인 완료"는 상태 화면을 거치지 않고 결과 화면을 바로 연다. 사건 지점 시간이 없으면
    // 결과 화면이 상태 화면(분석 완료 안내)으로 보낸다. 관리자는 관리·감독 안내창 때문에 상태 화면부터 연다 (D-204)
    final done = v.status == VideoStatus.finished || v.status == VideoStatus.exhausted;
    if (!admin && done && !v.maskedDeleted) return () => context.go('/videos/${v.videoId}/results');
    return () => context.go('/videos/${v.videoId}');
  }
}

/// 사건 이름 수정 창. [저장]하면 앞뒤 공백을 지운 새 이름을 돌려준다.
class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.initial});

  final String initial;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _name = TextEditingController(text: widget.initial);
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = caseNameEmptyMessage);
      return;
    }
    Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const WordText('사건 이름 수정'),
    content: SizedBox(
      width: 392,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            maxLength: caseNameMaxLength,
            decoration: InputDecoration(hintText: '사건 이름을 입력해 주세요', errorText: _error, counterText: ''),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onSubmitted: (_) => _save(),
          ),
          // 이름은 계정마다 따로다 (D-240)
          const SmallText('변경한 이름은 나에게만 보이며, 상대방 계정에는 반영되지 않습니다.'),
        ],
      ),
    ),
    actions: [
      OutlinedButton(onPressed: () => Navigator.pop(context), child: const WordText('취소')),
      FilledButton(onPressed: _save, child: const WordText('저장')),
    ],
  );
}

/// 위쪽 필터 칩. 고른 칩은 진한 바탕에 흰 글자, 나머지는 흰 바탕에 연한 테두리.
class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? pillColor : Colors.white.withValues(alpha: 0.06),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
      side: BorderSide(color: selected ? pillColor : Colors.white.withValues(alpha: 0.14)),
    ),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: WordText(
          label,
          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: selected ? whiteColor : picTextColor),
        ),
      ),
    ),
  );
}

/// 검색 카드: 넓은 입력칸 + 진한 [검색] 버튼. 글자를 칠 때마다 거르고, 버튼은 키보드만 닫는다 (D-237 화면 검색).
class _SearchBar extends StatelessWidget {
  const _SearchBar({required this.controller, required this.onChanged});

  final TextEditingController controller;
  final VoidCallback onChanged;

  @override
  // 칩과 같은 높이의 작은 알약 검색칸. 글자를 칠 때마다 거르고, 오른쪽 돋보기 버튼은 키보드만 닫는다
  Widget build(BuildContext context) => DarkGlass(
    radius: 999,
    padding: const EdgeInsets.only(left: 16, right: 4),
    child: Row(
      children: [
        const Icon(Icons.search, size: 18, color: picSubColor),
        const SizedBox(width: 8),
        Expanded(
          child: TextField(
            controller: controller,
            onChanged: (_) => onChanged(),
            style: const TextStyle(fontSize: 14, color: picTextColor),
            cursorColor: picAccentLightColor,
            decoration: const InputDecoration(
              hintText: '사건 이름으로 검색',
              hintStyle: TextStyle(fontSize: 14, color: picSubColor),
              isDense: true,
              contentPadding: EdgeInsets.symmetric(vertical: 12),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
            ),
          ),
        ),
        IconButton(
          tooltip: '검색',
          onPressed: () => FocusScope.of(context).unfocus(),
          style: IconButton.styleFrom(backgroundColor: pillColor, foregroundColor: whiteColor),
          constraints: const BoxConstraints.tightFor(width: 34, height: 34),
          padding: EdgeInsets.zero,
          icon: const Icon(Icons.arrow_forward_rounded, size: 18),
        ),
      ],
    ),
  );
}

/// 목록을 담는 어두운 유리 카드. 줄마다 [LineRow]가 아래 선을 긋는다.
class _ListCard extends StatelessWidget {
  const _ListCard({required this.rows});

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => DarkGlass(
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
  );
}

/// 목록 한 줄: 왼쪽 상태 배지 · 가운데 사건 이름과 상대 이름 · 오른쪽 열람기한과 휴지통.
/// 누르면 상태 화면(영상 없는 사건은 업로드 화면)으로 간다. 이름 옆 연필로 이름을 고친다 (D-237).
class _VideoRow extends StatelessWidget {
  const _VideoRow(this.row, {required this.admin, required this.onTap, this.onRename, this.onDelete});

  final ListRow row;
  final bool admin;
  final VoidCallback? onTap;
  final VoidCallback? onRename;
  final VoidCallback? onDelete;

  String get _person => (admin ? row.videoCase?.victimName : row.videoCase?.adminName) ?? '';

  /// 사건 이름만 보인다. 파일 이름은 사건 이름이 없을 때만 대신 보인다 (D-241).
  Widget get _name => Row(
    children: [
      Flexible(
        child: WordText(
          row.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: picTextColor),
        ),
      ),
      if (row.videoCase != null) EditIconButton(tooltip: '사건 이름 수정', onPressed: onRename ?? () {}, color: picSubColor),
    ],
  );

  /// 둘째 줄: 상대 계정 이름.
  Widget get _personLine => Row(
    spacing: 6,
    children: [
      WordText(admin ? '피해자' : '관리자', style: const TextStyle(fontSize: 14, color: picSubColor)),
      Flexible(
        child: WordText(
          _person.isEmpty ? '—' : _person,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 14, color: picTextColor),
        ),
      ),
    ],
  );

  Widget get _deleteButton => SizedBox(
    width: _deleteColumnWidth,
    child: row.videoCase == null
        ? null
        : Center(
            child: DeleteIconButton(tooltip: '사건 삭제', onPressed: onDelete ?? () {}),
          ),
  );

  /// 열람기한. 날짜만 보이고 시각까지는 상태 화면에서 본다 (D-190).
  Widget _expires(String? expires) => expires == null
      ? const WordText('열람기한: 업로드 완료 후 정해집니다', style: TextStyle(fontSize: 14, color: picSubColor))
      : Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            const WordText('열람기한', style: TextStyle(fontSize: 14, color: picSubColor)),
            WordText(formatKstDate(expires), style: const TextStyle(fontSize: 14, color: picTextColor)),
          ],
        );

  @override
  Widget build(BuildContext context) {
    final expires = row.video?.viewExpiresAt;
    final folded = _folded(context);
    return LineRow(
      onTap: onTap,
      dark: true,
      child: Padding(
        padding: EdgeInsets.fromLTRB(folded ? 16 : 24, 12, folded ? 4 : 12, 12),
        child: folded
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  Row(
                    children: [
                      _StatusBadge(row, admin: admin),
                      const Spacer(),
                      _deleteButton,
                    ],
                  ),
                  _name,
                  Wrap(spacing: 14, runSpacing: 4, children: [_personLine, _expires(expires)]),
                ],
              )
            : Row(
                children: [
                  SizedBox(
                    width: _badgeWidth,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: _StatusBadge(row, admin: admin),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [_name, _personLine],
                    ),
                  ),
                  const SizedBox(width: 16),
                  _expires(expires),
                  const SizedBox(width: 8),
                  _deleteButton,
                ],
              ),
      ),
    );
  }
}

/// 상태 배지: 상태 색을 옅게 깐 알약 + 같은 색 글자 (레퍼런스의 게시판 배지 모양).
/// 글자는 07장 2.2 그대로이고 색은 [statusDotStyle]이 글자로 고른다.
class _StatusBadge extends StatelessWidget {
  const _StatusBadge(this.row, {required this.admin});

  final ListRow row;
  final bool admin;

  @override
  Widget build(BuildContext context) {
    final video = row.video;
    final label =
        row
            .pending // 수락 대기 중은 상태와 관계없이 기다림이다 (D-233)
        ? '수락 대기 중'
        : video == null
        ? (admin ? '업로드 필요' : '업로드 대기') // 피해자: 관리자가 아직 올리기 전 (D-312)
        : video.listLabel(admin: admin);
    final ended = !row.pending && video?.listGroup(admin: admin) == StatusGroup.ended;
    final color = statusDotStyle(label).text;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(999)),
      child: WordText(
        label,
        maxLines: 1,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: color,
          decoration: ended ? TextDecoration.lineThrough : null,
        ),
      ),
    );
  }
}

/// 비었을 때·검색 결과 없을 때 안내: 검은 윗선 아래 문장 + (있으면) 알약 버튼 (캔버스 `ListEmpty`).
class _EmptyNote extends StatelessWidget {
  const _EmptyNote({required this.title, required this.messages, this.action});

  final String title;
  final List<String> messages;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topLeft,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 620),
      child: Container(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.only(top: 28),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: accentLineColor)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 18,
          children: [
            WordText(
              title,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: picTextColor),
            ),
            for (final m in messages)
              WordText(m, style: const TextStyle(fontSize: 16, height: 1.7, color: picSubColor)),
            ?action,
          ],
        ),
      ),
    ),
  );
}
