import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/api/api.dart';
import '../../core/api/api_error.dart';
import '../../core/api/chat_socket.dart';
import '../../core/format.dart';
import '../../core/constants.dart';
import '../../core/models/account.dart';
import '../../core/models/message.dart';
import '../../core/models/video.dart';
import '../../core/session.dart';
import '../../core/widgets/common.dart';
import 'chat_rules.dart';
import 'notification_rules.dart';

/// 2.11 채팅 (두 계정). 왼쪽은 상대 계정(관리자 화면은 피해자, 피해자 화면은 관리자),
/// 오른쪽은 고른 사람과의 대화로, 사건 알림과 메시지를 시각순으로 섞는다 (D-335).
/// 대기 중인 사건 초대는 피해자가 [수락]하면 그 사건이 묶인다 (D-233). 관리자는 [수락]이 없고 할 일을 본다 (D-243).
/// 거절은 없다. 대화 아래에 메시지 흐름과 입력칸이 있고, 수락한 사건이 있는 상대에게만 보낸다 (D-297).
/// 22번·8번·메시지는 열 때와 [수락]·보내기 뒤에만 읽고, 새 메시지는 33번 WebSocket으로 받는다.
/// 화면이 열려 있는 동안만 연결하고 떠나면 닫는다 (D-286, D-303).
class NotificationsPage extends ConsumerStatefulWidget {
  const NotificationsPage({super.key});

  @override
  ConsumerState<NotificationsPage> createState() => _NotificationsPageState();
}

/// 한 상대 계정과 묶인 사건들. 22번 `peer_user_id`로 묶고, 29번 대화 상대([peer])도 같은 번호로 짝짓는다 (C-19 ⑧).
/// 사건을 모두 숨긴 상대는 [cases]가 비고 [peer]만 있다. 수락한 사건이 없어 29번에 없는 상대는 [peer]가 null이다 (D-303).
class _Person {
  _Person(this.id, this.name, this.cases, this.peer);

  /// 상대 계정 번호. 이름이 같은 두 계정을 구분한다.
  final int id;
  final String name;

  /// 오래된 사건부터 (대화는 위에서 아래로 시간 순).
  final List<VideoCase> cases;
  final ChatPeer? peer;

  /// 목록에 보일 가장 최근 시각. 가장 최근 사건의 연결 시각과 마지막 메시지 시각 중 늦은 쪽이다 (C-19 ⑦).
  /// 새 메시지가 오면 시각이 바뀌고 줄이 위로 올라온다.
  String? get latestAt {
    final times = [if (cases.isNotEmpty) cases.last.createdAt, ?peer?.lastMessage?.createdAt];
    if (times.isEmpty) return null;
    return times.reduce((a, b) => DateTime.parse(a).isAfter(DateTime.parse(b)) ? a : b);
  }
}

class _NotificationsPageState extends ConsumerState<NotificationsPage> {
  List<VideoCase>? _cases; // 22번. null이면 아직 읽는 중
  List<ChatPeer> _peers = []; // 29번
  List<VideoSummary> _videos = [];
  bool _admin = false;
  List<ChatMessage> _chat = []; // 고른 사람과의 최근 메시지 (30번)
  bool _sending = false;
  final _input = TextEditingController();
  int? _selected; // 고른 상대 계정 번호
  final _accepting = <int>{}; // [수락]을 누른 사건. 다시 누르지 못하게 막는다
  ChatSocket? _socket; // 33번
  StreamSubscription<ChatEvent>? _socketSub;
  Timer? _reconnectTimer;

  @override
  void initState() {
    super.initState();
    _load();
    _connect();
  }

  @override
  void dispose() {
    _reconnectTimer?.cancel();
    _socketSub?.cancel();
    _socket?.close(); // 화면을 떠나면 닫는다
    _input.dispose();
    super.dispose();
  }

  /// 33번에 연결한다. 연결 하나로 모든 상대의 메시지를 받는다.
  void _connect() {
    final socket = ref.read(chatSocketProvider)();
    _socket = socket;
    _socketSub = socket.events.listen(_onSocketEvent);
  }

  void _onSocketEvent(ChatEvent event) {
    switch (event) {
      case ChatMessageEvent():
        _onSocketMessage(event);
      case ChatClosedEvent(:final code):
        _onSocketClosed(code);
    }
  }

  /// 닫는 코드별 처리 (05장 33번, D-303). 4401은 로그인 화면으로, 4403은 조용히 멈추고,
  /// 4408은 멈추고 안내한다. 이 셋은 다시 연결하지 않는다. 그 밖의 끊김은 [pollInterval] 뒤 다시 연결한다.
  void _onSocketClosed(int code) {
    if (!mounted) return;
    switch (code) {
      case chatCloseNoSession:
        handleCommonError(context, ApiException(401, 'UNAUTHENTICATED'));
      case chatCloseBadOrigin:
        break;
      case chatCloseTooMany:
        showMessage(context, '다른 창에서 채팅을 열어 이 창의 실시간 연결을 닫았습니다. 화면을 다시 열면 이어집니다.');
      default:
        _reconnectTimer?.cancel();
        _reconnectTimer = Timer(pollInterval, _reconnect);
    }
  }

  /// 다시 연결한 뒤 끊겨 있던 동안 빠진 메시지를 채운다. 연결을 먼저 해서 그 사이에 온 것도 놓치지 않는다.
  /// 지금 고른 상대는 30번을 `?after_id=(마지막으로 받은 id)`로 불러 붙이고, 나머지는 29번을 다시 읽는다.
  Future<void> _reconnect() async {
    if (!mounted) return;
    _socketSub?.cancel();
    _connect();
    final current = _selected == null ? null : peerOf(_selected!, _peers);
    if (current != null) {
      final lastId = _chat.isEmpty ? null : _chat.map((m) => m.id).reduce((a, b) => a > b ? a : b);
      try {
        final missed = await ref.read(apiProvider).chatMessages(current.peerUserId, afterId: lastId); // 30
        if (!mounted) return;
        final merged = mergeMessages(_chat, missed);
        if (merged.length != _chat.length) {
          setState(() => _chat = merged);
          WidgetsBinding.instance.addPostFrameCallback((_) => _markRead(current, merged));
        }
      } catch (_) {} // 못 채우면 다음에 열 때 다시 읽는다
    }
    await _loadPeers();
    if (mounted) ref.invalidate(notificationBadgeProvider);
  }

  /// 받은 메시지를 반영한다. 같은 `id`는 버린다. 지금 고른 상대면 대화에 붙이고(상대가 보낸 것이면 읽음 처리),
  /// 그 밖의 상대이거나 모르는 상대면 29번을 다시 읽어 목록 요약과 안 읽은 수를 맞춘다 (D-303).
  Future<void> _onSocketMessage(ChatMessageEvent e) async {
    if (!mounted) return;
    final current = _selected == null ? null : peerOf(_selected!, _peers);
    if (current != null && current.peerUserId == e.peerUserId) {
      if (_chat.any((m) => m.id == e.message.id)) return;
      setState(() => _chat = mergeMessages(_chat, [e.message]));
      if (e.message.mine) {
        await _loadPeers(); // 다른 탭에서 보낸 것. 목록 요약만 맞춘다
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) => _markRead(current, _chat));
      }
      return;
    }
    final known = _peers.where((p) => p.peerUserId == e.peerUserId).firstOrNull;
    if ((known?.lastMessage?.id ?? 0) >= e.message.id) return; // 이미 반영된 메시지
    await _loadPeers();
    if (mounted) ref.invalidate(notificationBadgeProvider);
  }

  /// 29번 대화 목록. 못 읽으면(서버에 아직 없을 수 있다) 비워 두고 알림 카드는 그대로 보인다.
  Future<void> _loadPeers() async {
    var peers = <ChatPeer>[];
    try {
      peers = (await ref.read(apiProvider).chats()).items; // 29
    } catch (_) {}
    if (mounted) setState(() => _peers = peers);
  }

  /// 고른 사람의 최근 메시지를 읽고(30번), 화면에 그린 뒤 읽음으로 알린다(32번) (D-303).
  Future<void> _openChat(int? id) async {
    final peer = id == null ? null : peerOf(id, _peers);
    if (peer == null) {
      if (mounted) setState(() => _chat = []);
      return;
    }
    try {
      final messages = await ref.read(apiProvider).chatMessages(peer.peerUserId); // 30
      if (!mounted || _selected != id) return; // 그 사이 다른 사람을 골랐다
      setState(() => _chat = messages);
      WidgetsBinding.instance.addPostFrameCallback((_) => _markRead(peer, messages));
    } catch (e) {
      if (!mounted) return;
      if (e is ApiException && e.code == 'CHAT_NOT_FOUND') {
        await _loadPeers(); // 없는 대화다. 목록을 새로 그린다 (D-287)
      } else {
        handleCommonError(context, e);
      }
    }
  }

  /// 보인 메시지 중 가장 큰 id까지 읽음으로 알린다. 실패하면 조용히 넘어간다(다음에 열 때 다시 처리, D-289).
  Future<void> _markRead(ChatPeer peer, List<ChatMessage> shown) async {
    if (shown.isEmpty) return;
    final lastId = shown.map((m) => m.id).reduce((a, b) => a > b ? a : b);
    try {
      await ref.read(apiProvider).markChatRead(peer.peerUserId, lastId); // 32
    } catch (_) {
      return;
    }
    await _loadPeers();
    if (mounted) ref.invalidate(notificationBadgeProvider); // 읽음 처리 뒤 메뉴 배지를 다시 센다 (D-303)
  }

  void _select(_Person p) {
    setState(() => _selected = p.id);
    _openChat(p.id);
    WidgetsBinding.instance.addPostFrameCallback((_) => _markNoticesSeen(p));
  }

  /// 그린 대화의 알림 카드 중 가장 늦은 카드 시각까지 봤다고 알린다(34번). 수락 전 초대도 포함한다.
  /// 실패하면 조용히 넘어간다(다음에 열 때 다시 처리) (D-338).
  Future<void> _markNoticesSeen(_Person p) async {
    if (p.id <= 0) return; // 상대 번호가 없는 옛 서버 응답
    final times = [
      for (final c in p.cases)
        for (final m in _messagesOf(c)) DateTime.parse(noticeAt(m, c)),
    ];
    if (times.isEmpty) return;
    final latest = times.reduce((a, b) => a.isAfter(b) ? a : b);
    final seen = p.cases.map((c) => c.noticesSeenAt).nonNulls.map(DateTime.parse);
    if (seen.isNotEmpty && !latest.isAfter(seen.reduce((a, b) => a.isAfter(b) ? a : b))) return; // 이미 봤다
    try {
      await ref.read(apiProvider).markNoticesSeen(p.id, latest.toUtc().toIso8601String()); // 34
    } catch (_) {
      return;
    }
    if (mounted) ref.invalidate(notificationBadgeProvider);
  }

  /// 메시지 보내기 (31번). 응답 메시지를 대화에 합치고, 목록 요약을 위해 29번을 다시 읽는다.
  Future<void> _send(ChatPeer peer) async {
    final text = _input.text.trim();
    if (text.isEmpty || text.length > maxMessageLength || _sending) return;
    setState(() => _sending = true);
    try {
      final sent = await ref.read(apiProvider).sendChat(peer.peerUserId, text); // 31
      if (!mounted) return;
      _input.clear();
      final current = _selected == null ? null : peerOf(_selected!, _peers);
      if (current?.peerUserId == peer.peerUserId) setState(() => _chat = mergeMessages(_chat, [sent]));
      await _loadPeers();
    } catch (e) {
      if (!mounted) return;
      if (e is ApiException && e.code == 'CHAT_NOT_FOUND') {
        await _loadPeers();
      } else {
        handleCommonError(context, e);
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _load() async {
    final api = ref.read(apiProvider);
    try {
      final me = await ref.read(meProvider.future);
      final admin = me.isAdmin;
      final cases = await api.cases(); // 22
      var videos = <VideoSummary>[];
      try {
        videos = await api.videos(); // 8. 못 읽으면 초대 알림만 보인다
      } catch (_) {}
      var peers = <ChatPeer>[];
      try {
        peers = (await api.chats()).items; // 29. 못 읽으면 채팅 부분만 빈다
      } catch (_) {}
      refreshSession(ref); // 메뉴 배지 수도 다시 센다
      if (!mounted) return;
      setState(() {
        _admin = admin;
        _videos = videos;
        _cases = cases;
        _peers = peers;
        final people = _grouped();
        // 처음은 맨 위 사람이다(피해자는 수락할 초대가 있는 관리자가 맨 위에 온다)
        if (_selected == null || !people.any((p) => p.id == _selected)) {
          _selected = people.firstOrNull?.id;
        }
      });
      await _openChat(_selected);
      final shown = _grouped().where((p) => p.id == _selected).firstOrNull;
      if (shown != null) WidgetsBinding.instance.addPostFrameCallback((_) => _markNoticesSeen(shown));
    } catch (e) {
      if (mounted) handleCommonError(context, e);
    }
  }

  String _nameOf(VideoCase c) => _admin ? c.victimName : c.adminName ?? '관리자';

  /// 피해자는 수락할 초대가, 관리자는 할 일이 있는 사건인지.
  bool _needsAction(VideoCase c) =>
      _admin ? adminTodoCount(_videos.where((v) => v.caseId == c.id).toList()) > 0 : c.pending;

  /// 상대 계정 번호(22·29번 `peer_user_id`)별로 묶는다. 이름이 같아도 번호가 다르면 다른 줄이다 (C-19 ⑧).
  /// 할 일이 있는 사람이 먼저이고, 그다음 최근 시각 순이다.
  /// 29번에만 있는 상대(사건을 모두 숨긴 경우)도 한 줄로 붙인다 (D-303).
  List<_Person> _grouped() {
    final byId = <int, List<VideoCase>>{};
    final names = <int, String>{};
    for (final c in _cases ?? <VideoCase>[]) {
      final id = c.peerUserId ?? -c.id; // 번호가 없는 응답(옛 서버)은 사건마다 따로 둔다
      byId.putIfAbsent(id, () => []).add(c);
      names[id] = _nameOf(c);
    }
    for (final p in _peers) {
      byId.putIfAbsent(p.peerUserId, () => []);
      names.putIfAbsent(p.peerUserId, () => p.peerName);
    }
    final people = [
      for (final e in byId.entries)
        _Person(
          e.key,
          names[e.key]!,
          e.value..sort((a, b) => a.createdAt.compareTo(b.createdAt)),
          peerOf(e.key, _peers),
        ),
    ];
    bool first(_Person p) => p.cases.any(_needsAction);
    return people..sort((a, b) {
      if (first(a) != first(b)) return first(a) ? -1 : 1;
      final at = a.latestAt, bt = b.latestAt;
      if (at == null || bt == null) return at == null ? (bt == null ? 0 : 1) : -1;
      return DateTime.parse(bt).compareTo(DateTime.parse(at));
    });
  }

  Future<void> _accept(VideoCase c) async {
    setState(() => _accepting.add(c.id));
    try {
      // 26번 사건 초대 수락 (D-233). 데모에서는 다른 버튼처럼 "눌렀다" 팝업을 먼저 띄운다
      await backendNotice(context, ref, '수락');
      await ref.read(apiProvider).acceptCase(c.id); // 26
      if (!mounted) return;
      showMessage(context, '사건을 수락했습니다. 사건 목록에서 볼 수 있습니다.');
      await _load();
    } catch (e) {
      if (mounted) handleCommonError(context, e);
    } finally {
      if (mounted) setState(() => _accepting.remove(c.id));
    }
  }

  /// 사건의 알림 (규칙은 notification_rules.dart).
  List<NoticeMessage> _messagesOf(VideoCase c) => messagesOf(c, _videos, admin: _admin);

  /// 왼쪽 목록 한 줄의 요약: "가장 최근 알림 · 가장 최근 채팅" (D-297).
  /// 알림은 가장 최근 사건의 마지막 알림을 짧은 상태 이름으로, 채팅은 29번의 마지막 메시지 내용 전부다. 없는 쪽은 뺀다.
  String _summaryOf(_Person p) {
    final notice = p.cases.isEmpty ? null : noticeLabel(_messagesOf(p.cases.last).last);
    final chat = p.peer?.lastMessage?.body;
    return [?notice, ?chat].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    if (_cases == null) {
      return const PageFrame(
        current: NavItem.notifications,
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    final people = _grouped();
    if (people.isEmpty) {
      return const PageFrame(
        current: NavItem.notifications,
        title: '채팅',
        child: StateCard(icon: Icons.notifications_none, title: '새 알림이 없습니다'),
      );
    }
    final selected = people.firstWhere((p) => p.id == _selected, orElse: () => people.first);
    final list = _PersonList(
      admin: _admin,
      people: people,
      selectedId: selected.id,
      summaryOf: _summaryOf,
      onSelect: _select,
    );
    final talk = _Conversation(
      person: selected,
      admin: _admin,
      messagesOf: _messagesOf,
      accepting: _accepting,
      onAccept: _accept,
      chat: _chat,
      peer: selected.peer,
      input: _input,
      sending: _sending,
      onSend: _send,
    );
    // 본문 전체를 스크롤하지 않고 창 높이에 맞춘다. 목록과 대화가 각자 스크롤하고, 입력칸은 아래에 고정된다 (D-297)
    final scrollList = DarkGlass(
      radius: 22,
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
      child: SingleChildScrollView(child: list),
    );
    final talkPanel = DarkGlass(radius: 22, padding: const EdgeInsets.fromLTRB(28, 22, 28, 18), child: talk);
    return PageFrame(
      current: NavItem.notifications,
      scrollBody: false,
      child: isNarrow(context)
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                ConstrainedBox(constraints: const BoxConstraints(maxHeight: 180), child: scrollList),
                Expanded(child: talkPanel),
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // design_car: 목록과 대화를 어두운 유리판 두 장으로 나눈다
                SizedBox(width: 320, child: RiseIn(child: scrollList)),
                const SizedBox(width: 20),
                Expanded(
                  child: RiseIn(delay: const Duration(milliseconds: 90), child: talkPanel),
                ),
              ],
            ),
    );
  }
}

/// 사건 이름. 이름이 없는 사건(지금 백엔드)은 상대 이름으로 부른다.
String _caseTitle(VideoCase c, {required bool admin}) => c.name ?? '${admin ? c.victimName : c.adminName ?? '관리자'}의 사건';

class _PersonList extends StatelessWidget {
  const _PersonList({
    required this.admin,
    required this.people,
    required this.selectedId,
    required this.summaryOf,
    required this.onSelect,
  });

  final bool admin;
  final List<_Person> people;
  final int selectedId;
  final String Function(_Person) summaryOf;
  final ValueChanged<_Person> onSelect;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '${admin ? '피해자' : '관리자'} 목록',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 어느 상대를 골라도 항상 보이게 목록 위에 둔다 (D-288, D-303)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
            child: Row(
              spacing: 8,
              children: [
                WordText(
                  admin ? '피해자' : '관리자',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: pointColor,
                    letterSpacing: 0.4,
                  ),
                ),
                // 안 읽은 수 배지와 헷갈리지 않게 숫자만 따로 두지 않는다
                WordText('${people.length}명', style: const TextStyle(fontSize: 13, color: noteColor)),
              ],
            ),
          ),
          // 카드 상자 없이 hair 줄 목록. 왼쪽에 라디오 버튼 같은 점을 두고, 고른 줄은 파란 점 + 파란 이름이다
          for (final p in people)
            Semantics(
              selected: p.id == selectedId,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: InkWell(
                  onTap: () => onSelect(p),
                  borderRadius: BorderRadius.circular(16),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    // 고른 줄은 분홍빛 유리 판, 나머지는 판 없이
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      color: p.id == selectedId ? const Color(0x24E06AAE) : Colors.transparent,
                      border: Border.all(color: p.id == selectedId ? const Color(0x4DE06AAE) : Colors.transparent),
                    ),
                    padding: const EdgeInsets.fromLTRB(10, 12, 12, 12),
                    child: Row(
                      spacing: 12,
                      children: [
                        _Avatar(p.name, selected: p.id == selectedId),
                        Expanded(child: _rowText(p)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 한 줄의 글자: 이름 · 시각, 그 아래 요약 · 안 읽은 수.
  Widget _rowText(_Person p) {
    final selected = p.id == selectedId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Row(
          spacing: 8,
          children: [
            Expanded(
              child: WordText(
                p.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: selected ? pointColor : inkColor),
              ),
            ),
            if (p.latestAt case final at?) SmallText(formatKstMinute(at).substring(5)), // "MM-DD HH:mm"
          ],
        ),
        // 시간 아래까지 한 줄을 쓰고, 넘치면 "..."로 줄인다. 안 읽은 수는 그 줄 오른쪽 끝에 둔다 (D-297, D-303)
        Row(
          spacing: 8,
          children: [
            Expanded(
              child: WordText(
                summaryOf(p),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: subColor, height: 1.5),
              ),
            ),
            if ((p.peer?.unread ?? 0) > 0) _UnreadDot(p.peer!.unread),
          ],
        ),
      ],
    );
  }
}

/// design_car: 이름 첫 글자를 담은 둥근 얼굴. 고른 사람은 분홍 그라데이션이다.
class _Avatar extends StatelessWidget {
  const _Avatar(this.name, {this.selected = false, this.size = 40});

  final String name;
  final bool selected;
  final double size;

  @override
  Widget build(BuildContext context) {
    final letter = name.trim().isEmpty ? '?' : name.trim().characters.first;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: selected
            ? const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFFF08BC4), Color(0xFFC92A85)],
              )
            : null,
        color: selected ? null : const Color(0x1AFFFFFF),
        border: Border.all(color: selected ? const Color(0x66FFFFFF) : const Color(0x24FFFFFF)),
        boxShadow: selected ? const [BoxShadow(color: Color(0x55C92A85), blurRadius: 16)] : null,
      ),
      child: Text(
        letter,
        style: TextStyle(fontSize: size * 0.4, fontWeight: FontWeight.w700, color: selected ? Colors.white : inkColor),
      ),
    );
  }
}

/// 안 읽은 메시지 수를 보이는 빨간 숫자 동그라미 (D-303).
class _UnreadDot extends StatelessWidget {
  const _UnreadDot(this.count);

  final int count;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '안 읽은 메시지 $count개',
    child: Container(
      constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.center,
      decoration: const BoxDecoration(color: dangerColor, borderRadius: BorderRadius.all(Radius.circular(10))),
      child: WordText(
        '$count',
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: offWhiteColor),
      ),
    ),
  );
}

/// 고른 사람과의 대화. 사건 알림 카드와 메시지를 시각순으로 섞고, 날짜가 바뀌면 구분선을 긋는다 (D-335).
class _Conversation extends StatelessWidget {
  const _Conversation({
    required this.person,
    required this.admin,
    required this.messagesOf,
    required this.accepting,
    required this.onAccept,
    required this.chat,
    required this.peer,
    required this.input,
    required this.sending,
    required this.onSend,
  });

  final _Person person;
  final bool admin;
  final List<NoticeMessage> Function(VideoCase) messagesOf;
  final Set<int> accepting;
  final ValueChanged<VideoCase> onAccept;
  final List<ChatMessage> chat;

  /// 29번의 이 사람. null이면 수락한 사건이 없어 보낼 수 없다.
  final ChatPeer? peer;
  final TextEditingController input;
  final bool sending;
  final ValueChanged<ChatPeer> onSend;

  @override
  Widget build(BuildContext context) {
    final items = talkTimeline([for (final c in person.cases) (c, messagesOf(c))], chat);
    bool mine(TalkItem t) => switch (t) {
      TalkNotice(:final notice) => noticeIsMine(notice, admin: admin),
      TalkChat(:final message) => message.mine,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        // 큰 제목 + 검은 아래선 (캔버스 새 컨셉, D-305)
        // design_car: 얼굴 + 이름 + 역할·사건 수, 아래 옅은 선
        Container(
          padding: const EdgeInsets.only(bottom: 16),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: lineColor)),
          ),
          child: Row(
            spacing: 14,
            children: [
              _Avatar(person.name, selected: true, size: 48),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    WordText(
                      person.name,
                      style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, height: 1.25, color: inkColor),
                    ),
                    WordText(
                      '${admin ? '피해자' : '관리자'} · 사건 ${person.cases.length}건',
                      style: const TextStyle(fontSize: 13, color: subColor),
                    ),
                  ],
                ),
              ),
              const Tooltip(
                message: '메시지는 보낸 지 30일이 지나면 지워집니다.',
                child: Icon(Icons.info_outline_rounded, size: 20, color: noteColor),
              ),
            ],
          ),
        ),
        // 대화만 스크롤하고 입력칸은 아래에 고정한다. reverse라 처음부터 맨 아래(최근 메시지)가 보인다 (D-297)
        Expanded(
          child: SingleChildScrollView(
            reverse: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              // 구분선은 앞 칸과 날짜가 다를 때만 긋는다. 알림과 채팅 사이에도 날짜가 같으면 선이 없다
              children: [
                for (final (i, item) in items.indexed) ...[
                  if (i == 0 || formatKstDate(items[i - 1].at) != formatKstDate(item.at)) _DateDivider(item.at),
                  // 같은 쪽에서 같은 분에 연달아 온 칸은 카드·말풍선 구분 없이 맨 아래 것에만 시각을 붙인다
                  _item(
                    context,
                    item,
                    showTime: showTimeStamp(
                      item.at,
                      mine(item),
                      nextAt: i + 1 < items.length ? items[i + 1].at : null,
                      nextMine: i + 1 < items.length ? mine(items[i + 1]) : null,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        _Composer(peer: peer, input: input, sending: sending, onSend: onSend),
      ],
    );
  }

  Widget _item(BuildContext context, TalkItem item, {required bool showTime}) {
    final at = showTime ? item.at : null;
    switch (item) {
      case TalkChat(:final message):
        return _Bubble(message: message, mine: message.mine, showTime: showTime);
      case TalkNotice(notice: final m, videoCase: final c):
        final title = _caseTitle(c, admin: admin);
        return switch (m) {
          NoticeAccepted() => _NoticeCard(
            title: acceptedTitle(admin: admin),
            caseLine: title,
            mine: noticeIsMine(m, admin: admin),
            at: at,
          ),
          NoticeInvite() => _NoticeCard(
            title: inviteTitle(admin: admin),
            caseLine: title,
            mine: noticeIsMine(m, admin: admin),
            at: at,
            // 수락하면 오른쪽에 수락 카드가 따로 붙으므로, 요청 카드에는 수락 전 [수락]만 둔다
            footer: !admin && c.pending
                ? _NoticeButton(label: '수락', onPressed: accepting.contains(c.id) ? null : () => onAccept(c))
                : null,
          ),
          NoticeStatus(:final video, title: final noticeTitle, :final problem, :final action) => _NoticeCard(
            title: noticeTitle,
            problem: problem,
            caseLine: title, // 작은 글씨는 사건 이름만 (D-297)
            mine: noticeIsMine(m, admin: admin),
            at: at,
            // 카드는 누를 수 없고, 할 일이 남은 알림만 [수락]처럼 버튼으로 그 영상의 상태 화면에 간다 (D-304)
            footer: action == null
                ? null
                : _NoticeButton(label: action, onPressed: () => context.go('/videos/${video.videoId}')),
          ),
        };
    }
  }
}

/// 날짜가 바뀌는 곳의 구분선. 가운데에 날짜(YYYY-MM-DD)만 둔다.
class _DateDivider extends StatelessWidget {
  const _DateDivider(this.at);

  final String at;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Row(
      spacing: 12,
      children: [
        const Expanded(child: Divider(color: lineColor)),
        // design_car: 날짜를 작은 유리 알약에 담는다
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: const Color(0x14FFFFFF),
            border: Border.all(color: lineColor),
          ),
          child: SmallText(formatKstDate(at)),
        ),
        const Expanded(child: Divider(color: lineColor)),
      ],
    ),
  );
}

/// 알림 카드. 제목과 아래 작은 글씨로 사건 이름만 적는다 (design_car: 이모지·픽토그램 없음).
/// [problem]이면 제목을 실패 색으로 그린다. [mine]이면(내가 한 일) 오른쪽, 아니면 왼쪽에 둔다 (D-297).
/// [at]이 있으면 카드 바깥 안쪽 옆에 시각(HH:mm)만 보인다. 카드 자체는 누를 수 없고, 할 일은 [footer] 버튼으로 한다 (D-304).
class _NoticeCard extends StatelessWidget {
  const _NoticeCard({
    required this.title,
    required this.caseLine,
    this.problem = false,
    this.footer,
    this.at,
    required this.mine,
  });

  final String title;
  final String caseLine;
  final bool mine;
  final bool problem;
  final Widget? footer;
  final String? at;

  @override
  Widget build(BuildContext context) {
    final time = at;
    final stamp = time == null ? null : SmallText(formatKstMinute(time).substring(11)); // "HH:mm"
    final box = Flexible(child: _box());
    return Row(
      mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.end,
      spacing: 8,
      children: mine ? [?stamp, box] : [box, ?stamp],
    );
  }

  Widget _box() => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 340),
    // design_car: 왼쪽에 분홍(실패면 빨강) 띠를 두른 유리 카드
    child: Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: const Color(0x12FFFFFF),
        border: Border.all(color: const Color(0x1FFFFFFF)),
      ),
      child: Container(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: problem ? failColor : focusLineColor, width: 3)),
        ),
        padding: const EdgeInsets.fromLTRB(14, 12, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 2, // 제목과 사건 이름을 붙인다 (D-297)
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              spacing: 8,
              children: [
                Icon(
                  problem ? Icons.error_outline_rounded : Icons.notifications_active_outlined,
                  size: 18,
                  color: problem ? failColor : pointColor,
                ),
                Expanded(
                  child: WordText(
                    title,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      height: 1.35,
                      color: problem ? failChipColor : null, // 실패 알림은 제목을 실패 색으로
                    ),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 26),
              child: WordText(
                caseLine,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: noteColor),
              ),
            ),
            if (footer case final f?) Padding(padding: const EdgeInsets.only(top: 10, left: 26), child: f),
          ],
        ),
      ),
    ),
  );
}

/// 알림 카드 아래 버튼. [수락]과 영상 상태 알림의 버튼이 같은 모양이다 (D-304).
class _NoticeButton extends StatelessWidget {
  const _NoticeButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
    onPressed: onPressed,
    style: FilledButton.styleFrom(
      minimumSize: const Size(0, 36),
      padding: const EdgeInsets.symmetric(horizontal: 18),
      shape: const StadiumBorder(),
    ),
    child: WordText(label),
  );
}

/// 메시지 말풍선. 내 것은 오른쪽, 상대 것은 왼쪽이고 시각(HH:mm)을 옆에 붙인다 (D-297).
class _Bubble extends StatelessWidget {
  const _Bubble({required this.message, required this.mine, this.showTime = true});

  final ChatMessage message;
  final bool mine;

  /// 같은 쪽에서 같은 분에 연달아 보냈으면 맨 아래 말풍선에만 시각을 붙인다.
  final bool showTime;

  @override
  Widget build(BuildContext context) {
    final time = showTime ? SmallText(formatKstMinute(message.createdAt).substring(11)) : null; // "HH:mm"
    final box = Flexible(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: DecoratedBox(
          decoration: BoxDecoration(
            // design_car: 내 것은 분홍 그라데이션, 상대 것은 옅은 유리. 말 꼬리 쪽 모서리만 덜 둥글다
            gradient: mine
                ? const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFFD9459A), Color(0xFFB02373)],
                  )
                : null,
            color: mine ? null : const Color(0x17FFFFFF),
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(18),
              topRight: const Radius.circular(18),
              bottomLeft: Radius.circular(mine ? 18 : 6),
              bottomRight: Radius.circular(mine ? 6 : 18),
            ),
            border: mine ? null : Border.all(color: const Color(0x1FFFFFFF)),
            boxShadow: mine ? const [BoxShadow(color: Color(0x40C92A85), blurRadius: 14, offset: Offset(0, 4))] : null,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: WordText(
              message.body,
              style: TextStyle(fontSize: 15.5, height: 1.5, color: mine ? Colors.white : inkColor),
            ),
          ),
        ),
      ),
    );
    return Row(
      mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.end,
      spacing: 8,
      children: mine ? [?time, box] : [box, ?time],
    );
  }
}

/// 메시지 입력칸 + [보내기]. 수락한 사건이 없으면([peer]가 null) 막고 안내한다 (D-297).
class _Composer extends StatelessWidget {
  const _Composer({required this.peer, required this.input, required this.sending, required this.onSend});

  final ChatPeer? peer;
  final TextEditingController input;
  final bool sending;
  final ValueChanged<ChatPeer> onSend;

  @override
  Widget build(BuildContext context) {
    final t = peer;
    if (t == null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: const Color(0x0DFFFFFF),
          border: Border.all(color: lineColor),
        ),
        child: const Row(
          spacing: 8,
          children: [
            Icon(Icons.lock_outline_rounded, size: 18, color: noteColor),
            Expanded(child: SmallText('사건을 수락하면 메시지를 보낼 수 있습니다.')),
          ],
        ),
      );
    }
    // design_car: 알약 모양 입력칸 안에 둥근 [보내기]
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 4, 6, 4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: const Color(0x14FFFFFF),
        border: Border.all(color: const Color(0x2EFFFFFF)),
      ),
      child: Row(
        spacing: 8,
        children: [
          Expanded(
            child: TextField(
              controller: input,
              maxLength: maxMessageLength,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => onSend(t), // Enter로 보내기
              decoration: const InputDecoration(
                hintText: '메시지를 입력하세요',
                counterText: '',
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                isDense: true,
                contentPadding: EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
          FilledButton.icon(
            onPressed: sending ? null : () => onSend(t),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 42),
              padding: const EdgeInsets.symmetric(horizontal: 18),
              shape: const StadiumBorder(),
            ),
            icon: const Icon(Icons.send_rounded, size: 18),
            label: const WordText('보내기'),
          ),
        ],
      ),
    );
  }
}
