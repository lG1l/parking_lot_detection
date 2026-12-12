import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/widgets/common.dart' show DialogBadge, WordText;

/// 관리자가 직접 입력해야 하는 서약 문장 (D-326).
const supervisionPledge = '본인은 비식별화 누락 부분을 가리고 촬영과 유포를 막을 것을 서약합니다';

/// 관리·감독 안내창 (07장 2.7, D-204, D-216, D-326). 후보 확인·완료·결과 화면에 들어갈 때마다 띄운다.
/// 서약 문장을 그대로 입력해야 [동의하고 열람]이 켜진다. 동의하면 true, [취소]면 false.
Future<bool> askSupervision(BuildContext context) async {
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const _SupervisionDialog(),
  );
  return ok ?? false;
}

class _SupervisionDialog extends StatefulWidget {
  const _SupervisionDialog();

  @override
  State<_SupervisionDialog> createState() => _SupervisionDialogState();
}

class _SupervisionDialogState extends State<_SupervisionDialog> {
  String _typed = '';

  /// 앞뒤 공백과 띄어쓰기 개수 차이는 봐준다. 글자는 서약 문장과 같아야 한다.
  bool get _matched => _normalize(_typed) == _normalize(supervisionPledge);

  static String _normalize(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ');

  @override
  Widget build(BuildContext context) {
    const body = TextStyle(fontSize: 15, height: 1.6);
    const lines = [
      '피해자가 함께 있는 자리에서 화면을 열고 클립을 확인해 주세요.',
      '[찾음]은 피해자와 함께 장면을 확인하고 합의한 뒤에 눌러 주세요.',
      '가려지지 않은 얼굴이나 번호판이 보이면, 그 부분을 포스트잇이나 손으로 화면에서 가린 채 보여 주세요.',
      '피해자가 화면을 촬영·녹화하거나 영상을 밖으로 유출하지 않도록 막아 주세요.',
    ];
    // design_car: 빛나는 방패 아이콘 · 굵은 제목 · 번호 붙은 안내 · 분홍 띠 서약 상자 · 입력칸
    return AlertDialog(
      contentPadding: const EdgeInsets.fromLTRB(36, 32, 36, 8),
      actionsPadding: const EdgeInsets.fromLTRB(36, 12, 36, 28),
      content: ConstrainedBox(
        // 서약 문장(16px 굵게)이 한 줄에 들어가는 너비. 화면이 좁으면 줄바꿈된다.
        constraints: const BoxConstraints(maxWidth: 640),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const DialogBadge(Icons.shield_outlined),
              const SizedBox(height: 18),
              const Text.rich(
                TextSpan(
                  style: TextStyle(fontSize: 26, fontWeight: FontWeight.w400, color: inkColor, height: 1.3),
                  children: [
                    TextSpan(text: '피해자와 '),
                    TextSpan(
                      text: '함께 열람',
                      style: TextStyle(fontWeight: FontWeight.w800, color: pointColor),
                    ),
                    TextSpan(text: '하고, 함께 고정합니다'),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              const WordText(
                '후보 클립과 결과는 주차장 관리자의 관리·감독 아래에서 피해자와 함께 확인하는 화면입니다.',
                style: TextStyle(fontSize: 15, height: 1.6, color: subColor),
              ),
              const SizedBox(height: 16),
              for (final (i, line) in lines.indexed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 12,
                    children: [
                      Container(
                        width: 24,
                        height: 24,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: pillColor.withValues(alpha: 0.18),
                          border: Border.all(color: focusLineColor.withValues(alpha: 0.6)),
                        ),
                        child: Text(
                          '${i + 1}',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: pointColor),
                        ),
                      ),
                      Expanded(child: WordText(line, style: body)),
                    ],
                  ),
                ),
              const SizedBox(height: 14),
              // 서약 상자: 왼쪽 분홍 띠 · 안내 · 서약 문장 · 입력칸
              Container(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
                decoration: BoxDecoration(
                  color: pillColor.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                  border: const Border(left: BorderSide(color: focusLineColor, width: 3)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const WordText('아래 문장을 그대로 입력해야 열 수 있습니다.', style: TextStyle(fontSize: 13, color: subColor)),
                    const SizedBox(height: 6),
                    const WordText(
                      supervisionPledge,
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: inkColor, height: 1.6),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const Key('supervision-pledge'),
                      autofocus: true,
                      // 엔터는 줄바꿈이 아니라 [동의하고 열람]. 문장이 다르면 아무 일도 없이 입력칸에 남는다 (D-352).
                      maxLines: 1,
                      textInputAction: TextInputAction.done,
                      onEditingComplete: () {
                        if (_matched) Navigator.pop(context, true);
                      },
                      // 붙여넣기로 넘기지 않게 선택·붙여넣기 메뉴를 끈다 (D-326)
                      enableInteractiveSelection: false,
                      onChanged: (v) => setState(() => _typed = v),
                      decoration: InputDecoration(
                        hintText: '서약 문장을 입력하세요',
                        filled: true,
                        fillColor: Colors.black.withValues(alpha: 0.25),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide.none,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: const BorderSide(color: lineColor),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: const BorderSide(color: focusLineColor, width: 1.5),
                        ),
                        suffixIcon: _matched ? const Icon(Icons.check_circle_rounded, color: pointColor) : null,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        OutlinedButton(onPressed: () => Navigator.pop(context, false), child: const WordText('취소')),
        FilledButton(onPressed: _matched ? () => Navigator.pop(context, true) : null, child: const WordText('동의하고 열람')),
      ],
    );
  }
}
