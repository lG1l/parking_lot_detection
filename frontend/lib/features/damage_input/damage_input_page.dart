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
import '../video_status/status_rules.dart';
import '../video_status/video_status_page.dart';
import 'geometry.dart';
import 'still_canvas.dart';

/// 입력 단계 (07장 2.6, 순서는 D-98·D-212). 순서가 단계 번호이고 _overlay의 "이 단계 이후" 판정에 쓰인다.
enum InputStep { vehicle, visibility, damage, corners, front, edges, extras, confirm }

/// 사진 고르기 검사 (D-83). 통과하면 null.
String? checkPhoto(String name, int size) {
  if (!photoExtensions.contains(fileExtension(name))) return 'jpg, png, heic 사진만 올릴 수 있습니다.';
  if (size > maxPhotoBytes) return '사진은 20MB까지 올릴 수 있습니다.';
  return null;
}

/// 11번 요청 본문 (05장 5.7, schema_version 6, D-208).
Map<String, Object> inputBody({
  required int stillFrameId,
  required int detId,
  required bool visible,
  required Box damageBox,
  required List<Pt> corners,
  required int frontEdge,
  required List<int> edges,
  String? description,
  String? photoKey,
}) => {
  'still_frame_id': stillFrameId,
  'schema_version': 6,
  'vehicle': {'det_id': detId},
  'damage': {
    'visible': visible,
    'damage_bbox': damageBox,
    'floor_corners': [
      for (final c in corners) [c.x, c.y],
    ],
    'front_edge': frontEdge,
    'damage_edges': edges,
    if (description != null && description.isNotEmpty) 'description': description,
    'photo_key': ?photoKey,
  },
};

enum _PhotoFailChoice { retry, withoutPhoto }

/// 2.6 차량 선택·파손 부위 입력. 단계 사이에는 서버를 부르지 않고 마지막 [저장]에서만 부른다 (D-36).
class DamageInputPage extends ConsumerStatefulWidget {
  const DamageInputPage({super.key, required this.videoId});

  final String videoId;

  @override
  ConsumerState<DamageInputPage> createState() => _DamageInputPageState();
}

class _DamageInputPageState extends ConsumerState<DamageInputPage> {
  int get _id => int.parse(widget.videoId);
  Api get _api => ref.read(apiProvider);

  String? _viewExpiresAt;
  String? _filename;
  Still? _still;
  Size? _natural;
  DateTime? _lastStillReload;
  bool _reupload = false;
  bool _stillFailed = false;

  InputStep _step = InputStep.vehicle;

  /// 네모칸 단계 첫 안내 창을 이미 띄웠는지. 이 화면을 여는 동안 한 번만 띄운다.
  bool _cornersNoticeShown = false;
  int? _detId;
  int? _hoverDetId;
  bool? _visible;
  Box? _damage;
  Pt? _dragStart;
  Box? _dragBox;
  List<Pt> _corners = [];
  int? _frontEdge;
  List<int> _edges = [];
  String? _stepError;
  PickedFile? _photo;
  String? _photoError;
  final _description = TextEditingController();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _open();
  }

  @override
  void dispose() {
    _description.dispose();
    super.dispose();
  }

  Detection? get _vehicle {
    final still = _still;
    if (still == null || _detId == null) return null;
    return still.detections.firstWhere((d) => d.detId == _detId);
  }

  bool get _entered =>
      _detId != null || _visible != null || _corners.isNotEmpty || _photo != null || _description.text.isNotEmpty;

  /// 9번으로 이 화면이 맞는지 본 뒤 10번을 한 번 부른다.
  Future<void> _open() async {
    try {
      final me = await ref.read(meProvider.future);
      final d = await _api.video(_id); // 9
      if (!mounted) return;
      // 입력을 마쳤거나 관리자 계정이면 입력 화면을 열지 않는다 (D-66, D-204)
      if (selectScreen(d, admin: me.isAdmin) != StatusScreen.input) {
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
      _reupload = still.detections.isEmpty; // 탐지 0건이면 재업로드 안내 (D-65)
    });
  }

  /// 이미지 URL이 만료됐으면 10번을 다시 불러 새 URL을 받는다 (D-41). 입력한 값은 그대로다.
  void _onImageError() {
    final last = _lastStillReload;
    if (last != null && DateTime.now().difference(last) < const Duration(seconds: 10)) return;
    _loadStill().catchError(_onError);
  }

  void _onError(Object e) {
    if (!mounted) return;
    if (handleCommonError(context, e)) return;
    final code = errorCode(e);
    if (needsStatusReload(code)) goStatus(context, _id, expired: isExpiredCode(code));
  }

  void _setError(String? message) => setState(() => _stepError = message);

  void _go(InputStep step) {
    setState(() {
      _step = step;
      _stepError = null;
    });
    // 네모칸 네 점은 후보 클립을 고르는 데 가장 중요하게 쓰여, 이 단계에 처음 들어올 때 한 번만 꼼꼼히 찍어 달라고 알린다.
    // [이전 단계]로 갔다가 다시 와도 띄우지 않는다
    if (step == InputStep.corners && !_cornersNoticeShown) {
      _cornersNoticeShown = true;
      _showCornersNotice();
    }
  }

  /// 네모칸 단계 첫 안내 창. 창 밖을 눌러도 닫히지 않고 [확인했습니다]로만 닫는다.
  Future<void> _showCornersNotice() => showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      icon: const DialogBadge(Icons.crop_free_rounded),
      title: const WordText('네모칸을 꼼꼼히 찍어 주세요', textAlign: TextAlign.center),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 392),
        child: const WordText(
          '이 네 점은 후보 영상을 고를 때 가장 중요하게 쓰입니다.\n차가 네모칸 안에 딱 들어오도록 정확히 찍어 주세요.',
          textAlign: TextAlign.center,
        ),
      ),
      actionsAlignment: MainAxisAlignment.center,
      actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const WordText('확인했습니다'))],
    ),
  );

  // ① 차량 고르기
  void _tapVehicle(double x, double y) {
    final picked = pickDetection(_still!.detections, x, y, _detId);
    setState(() {
      // 빈 곳을 누르면 null이라 선택이 풀린다 (D-221). 차를 바꾸거나 풀면 그려 둔 파손 사각형을 지운다 (D-231)
      if (picked != _detId) _damage = null;
      _detId = picked;
    });
  }

  void _hoverVehicle(double x, double y) {
    final hits = detectionsAt(_still!.detections, x, y);
    final id = hits.isEmpty ? null : hits.first.detId;
    if (id != _hoverDetId) setState(() => _hoverDetId = id);
  }

  // ③ 파손 부위 드래그
  void _dragEnd() {
    final box = _dragBox;
    setState(() {
      _dragStart = null;
      _dragBox = null;
    });
    if (box == null) return;
    // 차량 bbox 밖도 받는다. 다른 물체에 가려 bbox가 차를 덜 감쌀 수 있다 (D-231)
    setState(() => _damage = box);
    _setError(null);
  }

  // ④ 차량 네모칸 (바닥 네 꼭짓점)
  void _tapCorner(double x, double y) {
    if (_corners.length >= 4) return;
    final p = toImagePoint(x, y, 1, _natural!.width.round(), _natural!.height.round());
    if (_corners.contains(p)) return; // 같은 점을 두 번 찍지 못한다
    final next = [..._corners, p];
    if (next.length == 4 && isTwisted(next)) {
      setState(() {
        _corners = [];
        _frontEdge = null;
      });
      _setError('꼭짓점을 차 둘레를 따라 차례로 찍어주세요.');
      return;
    }
    // 변 번호가 점 순서에 묶여 있어 앞쪽 변·파손 변도 지운다 (D-212)
    setState(() {
      _corners = next;
      _frontEdge = null;
      _edges = [];
    });
    _setError(null);
  }

  /// 찍은 점을 끌어 옮긴다. 점 순서는 그대로라 앞쪽 변·파손 변 번호도 그대로다.
  /// 끝났을 때 네 점이 꼬였으면 끌기 전 자리로 되돌린다.
  List<Pt>? _cornersBeforeDrag;

  void _dragCorner(int index, Pt p) {
    _cornersBeforeDrag ??= _corners;
    setState(() => _corners = [for (var i = 0; i < _corners.length; i++) i == index ? p : _corners[i]]);
  }

  void _dragCornerEnd() {
    final before = _cornersBeforeDrag;
    _cornersBeforeDrag = null;
    if (_corners.length == 4 && isTwisted(_corners) && before != null) {
      setState(() => _corners = before);
      _setError('꼭짓점을 차 둘레를 따라 차례로 찍어주세요.');
      return;
    }
    _setError(null);
  }

  // ⑤ 앞쪽 변. 하나만 고르고, 다른 변을 누르면 그 변으로 바뀐다 (D-212)
  void _tapFront(int edge) {
    setState(() => _frontEdge = edge);
    _setError(null);
  }

  // ⑥ 파손 변
  void _tapEdge(int edge) {
    final r = toggleEdge(_edges, edge);
    setState(() => _edges = r.edges);
    _setError(r.blocked ? '이웃한 두 변만 고를 수 있습니다.' : null);
  }

  // ⑦ 사진
  Future<void> _pickPhoto() async {
    final file = await ref.read(browserProvider).pickFile(photoExtensions);
    if (file == null || !mounted) return;
    final error = checkPhoto(file.name, file.size);
    setState(() {
      _photoError = error;
      _photo = error == null ? file : _photo;
    });
  }

  /// 사진이 있으면 18번 → S3 PUT, 그다음 11번 (D-83).
  Future<void> _save() async {
    if (_saving) return;
    // 저장하면 고칠 수 없으므로 한 번 더 묻는다 (D-190)
    if (!await confirm(context, '저장한 뒤에는 입력을 고칠 수 없고, 바로 영상 분석을 시작합니다.', title: '입력을 저장할까요?', okLabel: '저장')) {
      return;
    }
    if (!mounted || _saving) return;
    setState(() => _saving = true); // 버튼을 바로 막는다
    // 백엔드 연결 필요: 18번 사진 URL 발급 → S3 PUT (사진이 있을 때) → 11번 입력 저장
    await backendNotice(context, ref, '저장');
    try {
      String? photoKey;
      final photo = _photo;
      if (photo != null) {
        photoKey = await _uploadPhoto(photo);
        if (photoKey == '') {
          setState(() => _saving = false); // 창을 닫음
          return;
        }
      }
      final text = _description.text.trim();
      await _api.saveInput(
        _id,
        inputBody(
          stillFrameId: _still!.stillFrameId,
          detId: _detId!,
          visible: _visible!,
          damageBox: _damage!,
          corners: _corners,
          frontEdge: _frontEdge!,
          edges: _edges,
          description: text.isEmpty ? null : text,
          photoKey: photoKey,
        ),
      ); // 11
      if (mounted) goStatus(context, _id); // 2단계 대기 화면
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _onError(e);
      if (errorCode(e) == 'VALIDATION_FAILED') _go(InputStep.vehicle);
    }
  }

  /// 올린 사진의 키. 사진 없이 저장하면 null, 사용자가 창을 닫으면 ''.
  Future<String?> _uploadPhoto(PickedFile photo) async {
    while (true) {
      // 18번 에러(RAW_EXPIRED·INVALID_STATE 등)는 창을 띄우지 않고 _save의 catch로 간다
      final presign = await _api.presignPhoto(_id, filename: composeHangul(photo.name), sizeBytes: photo.size);
      final status = await ref.read(browserProvider).putFile(presign.uploadUrl, photo);
      if (status == 200) return presign.photoKey;
      if (!mounted) return '';
      // S3 PUT 실패나 네트워크 오류일 때만 고르게 한다 (D-92)
      final choice = await showDialog<_PhotoFailChoice>(
        context: context,
        builder: (context) => AlertDialog(
          content: const WordText('사진을 올리지 못했습니다.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, _PhotoFailChoice.withoutPhoto),
              child: const WordText('사진 없이 저장'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, _PhotoFailChoice.retry),
              child: const WordText('다시 올리기'),
            ),
          ],
        ),
      );
      if (choice == null) return '';
      if (choice == _PhotoFailChoice.withoutPhoto) return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return PageFrame(
      canLeave: _confirmLeave,
      title: _reupload || _stillFailed || _still == null ? (_filename ?? '차량·파손 부위 입력') : null,
      child: _reupload
          ? _reuploadView(context)
          : _stillFailed
          ? StateCard(
              icon: Icons.error_outline,
              iconColor: failColor,
              title: '정지 장면을 불러오지 못했습니다.',
              actions: [
                FilledButton(
                  style: largeButtonStyle,
                  onPressed: () => _loadStill().catchError(_onError),
                  child: const WordText('다시 불러오기'),
                ),
              ],
            )
          : (_still == null || _natural == null)
          ? const Center(child: CircularProgressIndicator())
          : _stepView(context),
    );
  }

  /// 상단 바로 떠날 때 저장하지 않은 입력이 있으면 묻는다.
  Future<bool> _confirmLeave() async {
    if (!_entered) return true;
    return confirm(context, '저장하지 않은 입력은 사라집니다. 이 화면을 떠날까요?', okLabel: '떠나기', cancelLabel: '계속 입력');
  }

  Widget _reuploadView(BuildContext context) {
    return StateCard(
      icon: Icons.directions_car_outlined,
      messages: const [
        '이 장면에서 본인 차량을 찾지 못했습니다. 관리자에게 차가 이미 주차된 뒤의 장면부터 영상을 다시 잘라 '
            '같은 사건에 올려 달라고 요청해 주세요.',
      ],
      actions: [
        if (_still!.detections.isNotEmpty)
          OutlinedButton(onPressed: () => setState(() => _reupload = false), child: const WordText('차량 고르기로 돌아가기')),
      ],
    );
  }

  /// 단계 제목과 보조 안내 (07장 2.6 문구에서 번호를 뺐다. 번호는 단계 표시줄에 있다).
  (String, String?) get _instruction => switch (_step) {
    InputStep.vehicle => ('본인 차량을 눌러 선택해주세요', '마우스를 갖다대면 노란색으로 변합니다. 차량이 나뉘어 칠해진 경우 큰 부분을 선택해주세요.'),
    InputStep.visibility => ('파손 상황 입력하기', '다른 차나 기둥에 가려 지금 안 보여도, CCTV를 향한 면에 있다면 \'CCTV 쪽\'을 골라주세요.'),
    InputStep.damage =>
      _visible == true
          ? ('파손 부위를 드래그해 주세요', '가려진 부위는 짐작해서 그려도 됩니다. 사진/파손 부위 버튼을 통해 원하는 것을 드래그할 수 있습니다.')
          : ('보이지 않는 파손이 있을 위치를 작은 사각형으로 드래그해주세요', '가려진 부위는 짐작해서 그려도 됩니다. 사진/파손 부위 버튼을 통해 원하는 것을 드래그할 수 있습니다.'),
    InputStep.corners => ('차가 네모칸 안에 딱 들어오도록 네 꼭짓점을 차례로 눌러주세요', '가려진 꼭짓점은 짐작해서 찍어도 됩니다. 점을 드래그하면 이동시킬 수 있습니다.'),
    InputStep.front => ('차의 앞쪽 변을 눌러주세요', '차량 앞쪽이 보이지 않는다면 뒤쪽 변을 눌러주세요.'),
    InputStep.edges => ('파손이 있는 쪽 변을 눌러주세요', '모서리 파손이라면 이웃한 두 변을 눌러주세요.'),
    InputStep.extras => ('파손 사진과 설명을 남겨주세요', '비워 두고 다음으로 넘어가도 됩니다.'),
    InputStep.confirm => ('입력한 내용을 확인해주세요', '저장한 뒤에는 고칠 수 없습니다.'),
  };

  StillOverlay get _overlay {
    final s = _step.index;
    return StillOverlay(
      detections: _step == InputStep.vehicle ? _still!.detections : const [],
      hoveredDetId: _step == InputStep.vehicle ? _hoverDetId : null,
      selectedPolygon: _vehicle?.polygon,
      selectedStrong: _step == InputStep.vehicle,
      damageBox: s >= InputStep.damage.index ? (_dragBox ?? _damage) : null,
      damageCornersOnly: _step == InputStep.damage,
      corners: s >= InputStep.corners.index ? _corners : const [],
      frontEdge: s >= InputStep.front.index ? _frontEdge : null,
      edges: s >= InputStep.edges.index ? _edges : const [],
      edgesClickable: _step == InputStep.front || _step == InputStep.edges,
    );
  }

  Widget _canvas() {
    final drag = _step == InputStep.damage;
    return StillCanvas(
      imageUrl: _still!.imageUrl,
      natural: _natural!,
      overlay: _overlay,
      onImageError: _onImageError,
      onTap: switch (_step) {
        InputStep.vehicle => _tapVehicle,
        InputStep.corners => _tapCorner,
        _ => null,
      },
      onHover: _step == InputStep.vehicle ? _hoverVehicle : null,
      onDragStart: drag ? (p) => setState(() => _dragStart = p) : null,
      onDragUpdate: drag
          ? (p) {
              final start = _dragStart;
              if (start != null) setState(() => _dragBox = boxFromDrag(start, p));
            }
          : null,
      onDragEnd: drag ? _dragEnd : null,
      onEdgeTap: switch (_step) {
        InputStep.front => _tapFront,
        InputStep.edges => _tapEdge,
        _ => null,
      },
      onPointDrag: _step == InputStep.corners ? _dragCorner : null,
      onPointDragEnd: _step == InputStep.corners ? _dragCornerEnd : null,
    );
  }

  /// 파일 이름 · 단계 제목, 그 아래 왼쪽 정지 장면과 오른쪽 입력 패널 (캔버스 2.6).
  /// design_car: 위쪽 8칸 막대 대신 오른쪽 패널 안에 세로 단계 목록을 두고, 지금 단계만 펼쳐 안내·선택·버튼을 담는다.
  Widget _stepView(BuildContext context) {
    final (title, _) = _instruction;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 소제목 "입력 N / 8 · 단계 이름" + 파일 이름 | 상대 계정 | 열람기한, 큰 제목 (D-305)
        PageHeading(
          kicker: '입력 ${_step.index + 1} / ${_stepLabels.length} · ${_stepLabels[_step.index]}',
          notes: [?_filename, ...counterpartNote(ref, _id), viewExpiresText(_viewExpiresAt)],
        ),
        const SizedBox(height: 14),
        PageHeading(title: title, titleSize: 36),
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
                        child: _panel(context),
                      ),
                    ),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [_canvas(), const SizedBox(height: 20), _panel(context)],
                ),
        ),
      ],
    );
  }

  /// 단계 보조 안내 글자. 확인 단계("저장한 뒤에는 고칠 수 없습니다.")만 빨갛고 굵게.
  Widget _hintText(String hint) => _step == InputStep.confirm
      ? WordText(
          hint,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: failColor),
        )
      : WordText(hint, style: const TextStyle(fontSize: 14, height: 1.55, color: noteColor));

  /// 오른쪽 입력 패널: 머리(입력 단계 N / 8 + 가는 진행 막대) 아래 8단계 세로 목록.
  /// 끝난 단계는 분홍 체크, 지금 단계는 분홍 고리로 켜지고 그 아래에 안내 · 오류 · 단계별 칸 · 이전/다음 버튼이 펼쳐진다.
  Widget _panel(BuildContext context) {
    final current = _step.index;
    final total = _stepLabels.length;
    return Semantics(
      label: '입력 단계 ${current + 1} / $total',
      child: DarkGlass(
        radius: 24,
        padding: const EdgeInsets.fromLTRB(22, 22, 22, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 마지막 확인 단계는 단계 목록·진행 막대 없이 확인 내용만 바로 보인다
            if (_step == InputStep.confirm) ...[
              WordText(
                _stepLabels[current],
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: inkColor),
              ),
              const SizedBox(height: 12),
              _stepContent(context),
            ] else ...[
              Row(
                children: [
                  const WordText('입력 단계', style: kickerStyle),
                  const Spacer(),
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '${current + 1}',
                          style: const TextStyle(color: pointColor, fontWeight: FontWeight.w800),
                        ),
                        TextSpan(
                          text: ' / $total',
                          style: const TextStyle(color: subColor),
                        ),
                      ],
                    ),
                    style: const TextStyle(fontSize: 14),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: (current + 1) / total),
                  duration: const Duration(milliseconds: 400),
                  curve: Curves.easeOutCubic,
                  builder: (context, v, _) => LinearProgressIndicator(
                    value: v,
                    minHeight: 4,
                    color: focusLineColor,
                    backgroundColor: lineColor,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              // 끝난 단계는 한 줄로 접어 한 화면에 들어오게 한다 (펼치지 않는다)
              if (current > 0) _doneSummaryRow(current),
              for (var i = current; i < total; i++) _stepRow(i, last: i == total - 1),
            ],
            // 이전/다음은 단계 목록 밖 맨 아래에 따로 둔다 (단계 안 선택지와 헷갈리지 않게)
            const Divider(height: 1),
            Padding(padding: const EdgeInsets.symmetric(vertical: 14), child: _buttons()),
          ],
        ),
      ),
    );
  }

  /// 세로 목록 한 줄: 왼쪽 동그라미 + 다음 단계로 이어지는 세로선, 오른쪽 단계 이름 (지금 단계면 펼친 내용).
  Widget _stepRow(int i, {required bool last}) {
    final current = _step.index;
    final done = i < current;
    final now = i == current;
    final circle = AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      width: 26,
      height: 26,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: done ? pillColor : (now ? pillColor.withValues(alpha: 0.18) : Colors.transparent),
        border: Border.all(color: done || now ? pillColor : hairColor, width: now ? 2 : 1.5),
        boxShadow: now ? [BoxShadow(color: pillColor.withValues(alpha: 0.45), blurRadius: 14)] : null,
      ),
      child: done
          ? const Icon(Icons.check_rounded, size: 16, color: whiteColor)
          : WordText(
              '${i + 1}',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: now ? inkColor : noteColor),
            ),
    );
    final label = WordText(
      _stepLabels[i],
      style: TextStyle(
        fontSize: now ? 16 : 14,
        fontWeight: now ? FontWeight.w700 : FontWeight.w500,
        color: now ? inkColor : (done ? subColor : noteColor),
      ),
    );
    return Stack(
      children: [
        // 다음 단계로 이어지는 세로선. 끝난 구간은 분홍
        if (!last)
          Positioned(
            left: 12,
            top: 29,
            bottom: 4,
            child: Container(width: 2, color: done ? focusLineColor.withValues(alpha: 0.7) : lineColor),
          ),
        Padding(
          padding: EdgeInsets.only(bottom: last ? 10 : (now ? 18 : 11)),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              circle,
              const SizedBox(width: 14),
              Expanded(
                child: AnimatedSize(
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(padding: const EdgeInsets.only(top: 4), child: label),
                      if (now) ...[const SizedBox(height: 12), _stepContent(context)],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 끝난 [count]개 단계를 접은 한 줄: 체크 동그라미 · "1–N단계 완료".
  Widget _doneSummaryRow(int count) => Stack(
    children: [
      Positioned(
        left: 12,
        top: 29,
        bottom: 4,
        child: Container(width: 2, color: focusLineColor.withValues(alpha: 0.7)),
      ),
      Padding(
        padding: const EdgeInsets.only(bottom: 11),
        child: Row(
          children: [
            Container(
              width: 26,
              height: 26,
              decoration: const BoxDecoration(shape: BoxShape.circle, color: pillColor),
              child: const Icon(Icons.done_all_rounded, size: 15, color: whiteColor),
            ),
            const SizedBox(width: 14),
            WordText(count == 1 ? '1단계 완료' : '1–$count단계 완료', style: const TextStyle(fontSize: 14, color: subColor)),
          ],
        ),
      ),
    ],
  );

  /// 지금 단계에 펼치는 내용: 안내 · 오류 · 단계별 칸 · 이전/다음 버튼.
  Widget _stepContent(BuildContext context) {
    final (_, hint) = _instruction;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hint != null) ...[_hintText(hint), const SizedBox(height: 14)],
        if (_stepError != null) ...[
          WordText(_stepError!, style: const TextStyle(fontSize: 14, color: failColor)),
          const SizedBox(height: 14),
        ],
        for (final card in _section(context)) ...[card, const SizedBox(height: 14)],
      ],
    );
  }

  /// 단계 안 "다시 고르기" 버튼: 왼쪽 정렬, 되돌림 아이콘 + 글자. 고른 것이 없으면 막힌다.
  Widget _redoButton(String label, VoidCallback? onPressed) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: pointColor,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        minimumSize: const Size(0, 36),
      ),
      icon: const Icon(Icons.refresh_rounded, size: 18),
      label: WordText(label),
    ),
  );

  /// 패널 안 작은 칸 (유리 판 안에 다시 유리를 겹치지 않게 옅은 상자로).
  static Widget _innerBox(Widget child) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.04),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: lineColor),
    ),
    child: child,
  );

  /// 단계별 카드. 없으면 빈 목록.
  List<Widget> _section(BuildContext context) {
    Widget card(List<Widget> children) =>
        _innerBox(Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 14, children: children));
    return switch (_step) {
      InputStep.vehicle => const [],
      InputStep.visibility => [
        // 위 큰 제목은 "파손 상황 입력하기"라 질문을 한 줄 두고 고르는 칸을 둔다 (b77a783 문구)
        WordText('파손 부위는 차의 어느 쪽인가요?', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        Row(
          spacing: 10,
          children: [
            // 고르기만 하고 [다음]으로 넘어간다 (D-190). 이동 버튼(알약)과 헷갈리지 않게 라디오가 달린 네모 선택 칸으로 보인다
            // 저장 값은 그대로 visible이다 (CCTV 쪽 = true, 건너편 = false)
            for (final (value, label, icon) in const [
              (true, 'CCTV 쪽', Icons.videocam_outlined),
              (false, '건너편', Icons.swap_horiz_rounded),
            ])
              Expanded(
                child: _ChoiceTile(
                  label: label,
                  icon: icon,
                  selected: _visible == value,
                  onTap: () => setState(() => _visible = value),
                ),
              ),
          ],
        ),
      ],
      InputStep.damage => [_redoButton('파손 부위 다시 그리기', _damage == null ? null : () => setState(() => _damage = null))],
      InputStep.corners => [
        // 네 꼭짓점이 무엇인지: 찍는 동안 늘 보이게 단계 패널 안에 둔다 (분홍 띠 안내 상자)
        Container(
          padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(12),
            border: const Border(left: BorderSide(color: focusLineColor, width: 3)),
          ),
          child: const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: [
              Padding(
                padding: EdgeInsets.only(top: 1),
                child: Icon(Icons.lightbulb_outline_rounded, size: 18, color: pointColor),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    WordText(
                      '네 꼭짓점이란?',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: pointColor),
                    ),
                    WordText(
                      '내 차를 위에서 내려다봤을 때 생기는 직사각형의 꼭짓점입니다! 차량의 주차칸을 찍는다고 생각해주세요.',
                      style: TextStyle(fontSize: 13.5, height: 1.55, color: subColor),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        _redoButton(
          '네모칸 다시 찍기',
          _corners.isEmpty
              ? null
              : () => setState(() {
                  _corners = [];
                  _frontEdge = null;
                  _edges = [];
                  _stepError = null;
                }),
        ),
      ],
      // 칸 없이 다시 고르는 버튼만 (이동 버튼과 헷갈리지 않게 아이콘 달린 작은 글자 버튼)
      InputStep.front => [
        _redoButton('앞쪽 변 다시 고르기', _frontEdge == null ? null : () => setState(() => _frontEdge = null)),
      ],
      InputStep.edges => [_redoButton('파손 변 다시 고르기', _edges.isEmpty ? null : () => setState(() => _edges = []))],
      InputStep.extras => _extras(context),
      InputStep.confirm => [
        card([const SectionTitle('입력 내용'), _summary()]),
      ],
    };
  }

  List<Widget> _extras(BuildContext context) {
    final photo = _photo;
    return [
      _innerBox(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 10,
          children: [
            // 제목 오른쪽에 고른 사진 이름, 그 아래 [사진 바꾸기]·[사진 빼기]를 나란히 (D-190)
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              spacing: 12,
              children: [
                const SectionTitle('파손 사진'),
                if (photo != null)
                  Expanded(
                    child: WordText(
                      photo.name,
                      style: const TextStyle(fontSize: 14, color: subColor),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                OutlinedButton(onPressed: _pickPhoto, child: WordText(photo == null ? '사진 선택' : '사진 바꾸기')),
                if (photo != null)
                  OutlinedButton(onPressed: () => setState(() => _photo = null), child: const WordText('사진 빼기')),
              ],
            ),
            if (_photoError != null) WordText(_photoError!, style: const TextStyle(fontSize: 14, color: failColor)),
          ],
        ),
      ),
      _innerBox(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            const SectionTitle('파손 설명'),
            TextField(
              controller: _description,
              maxLength: maxDescriptionLength,
              maxLines: 2,
              decoration: const InputDecoration(hintText: '예: 조수석 뒷문 아래가 긁혔어요'),
            ),
          ],
        ),
      ),
    ];
  }

  /// 저장 전 확인표 (이름 · 값 두 칸).
  Widget _summary() {
    final photo = _photo;
    final text = _description.text.trim();
    final rows = [
      ('선택한 차량', '노랗게 칠한 차'),
      ('파손 방향', _visible == true ? 'CCTV 쪽' : '건너편'),
      ('파손 부위', '빨간 사각형'),
      ('차량 네모칸', '꼭짓점 ${_corners.length}개'),
      ('앞쪽 변', '초록 선'),
      ('파손 변', '${_edges.length}개'),
      ('사진', photo == null ? '없음' : photo.name),
      ('설명', text.isEmpty ? '없음' : text),
    ];
    // 선 표: 머리 아래 검은 선, 줄마다 연한 선 (D-305)
    const headStyle = TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: subColor);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.only(bottom: 8),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: accentLineColor)),
          ),
          child: const Row(
            children: [
              SizedBox(width: 96, child: WordText('항목', style: headStyle)),
              Expanded(child: WordText('입력 내용', style: headStyle)),
            ],
          ),
        ),
        for (final (name, value) in rows)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: lineColor)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 96,
                  child: WordText(name, style: const TextStyle(fontSize: 14, color: subColor)),
                ),
                Expanded(child: WordText(value, style: const TextStyle(fontSize: 14))),
              ],
            ),
          ),
      ],
    );
  }

  /// 패널 맨 아래 이동 버튼: 왼쪽 [← 이전 단계](글자 버튼), 오른쪽 [다음 →](분홍 알약).
  Widget _buttons() {
    Widget prev(InputStep? to) => TextButton.icon(
      onPressed: to == null || _saving ? null : () => _go(to),
      style: TextButton.styleFrom(foregroundColor: subColor, padding: const EdgeInsets.symmetric(horizontal: 12)),
      icon: const Icon(Icons.arrow_back_rounded, size: 18),
      label: const WordText('이전 단계'),
    );
    Widget next(String label, VoidCallback? onPressed) => FilledButton.icon(
      onPressed: onPressed,
      style: FilledButton.styleFrom(minimumSize: const Size(132, 44)),
      iconAlignment: IconAlignment.end,
      icon: Icon(label == '저장' ? Icons.check_rounded : Icons.arrow_forward_rounded, size: 18),
      label: WordText(label),
    );
    VoidCallback? go(InputStep to, bool enabled) => enabled ? () => _go(to) : null;
    final (Widget left, Widget right) = switch (_step) {
      InputStep.vehicle => (
        TextButton(
          onPressed: () => setState(() => _reupload = true),
          style: TextButton.styleFrom(foregroundColor: subColor, padding: const EdgeInsets.symmetric(horizontal: 12)),
          child: const WordText('내 차가 목록에 없습니다'),
        ),
        next('다음', go(InputStep.visibility, _detId != null)),
      ),
      InputStep.visibility => (prev(InputStep.vehicle), next('다음', go(InputStep.damage, _visible != null))),
      InputStep.damage => (prev(InputStep.visibility), next('다음', go(InputStep.corners, _damage != null))),
      InputStep.corners => (prev(InputStep.damage), next('다음', go(InputStep.front, _corners.length == 4))),
      InputStep.front => (prev(InputStep.corners), next('다음', go(InputStep.edges, _frontEdge != null))),
      InputStep.edges => (prev(InputStep.front), next('다음', go(InputStep.extras, _edges.isNotEmpty))),
      InputStep.extras => (prev(InputStep.edges), next('다음', go(InputStep.confirm, true))),
      InputStep.confirm => (prev(InputStep.extras), next('저장', _saving ? null : _save)),
    };
    return Row(children: [left, const Spacer(), right]);
  }
}

/// 단계 안 선택 칸 (예: 보임 / 안 보임). 네모 칸에 아이콘 · 이름 · 오른쪽 라디오 동그라미.
/// 고른 칸은 분홍 테두리와 옅은 분홍 바탕. 이동 버튼(알약)과 모양을 다르게 해 헷갈리지 않게 한다.
class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({required this.label, required this.icon, required this.selected, required this.onTap});

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    button: true,
    child: Material(
      color: selected ? pillColor.withValues(alpha: 0.16) : Colors.white.withValues(alpha: 0.04),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: selected ? focusLineColor : lineColor, width: selected ? 1.5 : 1),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          child: Row(
            spacing: 10,
            children: [
              Icon(icon, size: 20, color: selected ? pointColor : subColor),
              Expanded(
                child: WordText(
                  label,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? inkColor : subColor,
                  ),
                ),
              ),
              // 라디오 동그라미
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: selected ? focusLineColor : hairColor, width: selected ? 5 : 1.5),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// 입력 여덟 단계 이름 (07장 2.6). 소제목과 단계 막대가 같이 쓴다.
const _stepLabels = ['차량 고르기', '파손 방향', '파손 부위 드래그', '차량 네 꼭짓점 찍기', '앞쪽 변 고르기', '파손 변 고르기', '사진·설명 (선택)', '확인 후 저장'];
