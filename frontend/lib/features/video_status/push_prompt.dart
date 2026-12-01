import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/browser/browser.dart';
import '../../core/push.dart';
import '../../core/widgets/common.dart';

/// 영상 상태 화면이 분석을 기다리는 동안 보이는 알림 안내 카드 (D-358, D-370).
/// 아직 알림을 허용하지 않았고(PushStatus.off), 서버에 VAPID 키가 있고, [닫기]로 닫지 않았을 때만 보인다.
/// [알림 받기]를 눌러야 브라우저 허용 창을 띄운다.
class PushPromptCard extends ConsumerStatefulWidget {
  const PushPromptCard({super.key});

  @override
  ConsumerState<PushPromptCard> createState() => _PushPromptCardState();
}

class _PushPromptCardState extends ConsumerState<PushPromptCard> {
  bool _busy = false;
  late bool _dismissed = ref.read(browserProvider).readLocal(pushPromptDismissedKey) == '1';

  Future<void> _enable() async {
    setState(() => _busy = true);
    final status = await ref.read(pushProvider.notifier).enable();
    if (!mounted) return;
    setState(() => _busy = false);
    showMessage(context, pushStatusText(status));
  }

  void _dismiss() {
    ref.read(browserProvider).writeLocal(pushPromptDismissedKey, '1');
    setState(() => _dismissed = true);
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(pushProvider);
    final key = ref.watch(pushKeyProvider).value;
    if (_dismissed || status != PushStatus.off || key == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
        decoration: BoxDecoration(
          color: offWhiteColor,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: lineColor),
        ),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          spacing: 12,
          runSpacing: 12,
          children: [
            const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.notifications_active_outlined, color: focusLineColor),
                SizedBox(width: 12),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '분석이 끝나면 알려 드릴까요?',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: inkColor),
                      ),
                      SizedBox(height: 2),
                      Text(
                        '이 창을 닫아도 크롬 알림으로 알려 드립니다.',
                        style: TextStyle(fontSize: 13, color: subColor),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(onPressed: _busy ? null : _dismiss, child: const Text('닫기')),
                const SizedBox(width: 4),
                FilledButton(onPressed: _busy ? null : _enable, child: const Text('알림 받기')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
