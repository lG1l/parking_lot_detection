import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/push.dart';
import '../../core/models/account.dart';
import '../../core/session.dart';
import '../../core/settings.dart';
import '../../core/widgets/common.dart';

/// 설정 (두 계정). 마이페이지와 환경설정을 합쳤다 (D-291). 소제목 네 개:
/// 내 계정(닉네임, 계정 유형, 비밀번호 변경) · 보안 설정(로그아웃, 계정 삭제) ·
/// 환경 설정(화면 모드, 글자 크기) · 서비스(1:1 문의/공지사항, 이용약관).
///
/// 실제로 동작하는 것은 [로그아웃](2번)과 글자 크기(브라우저 저장, D-236)뿐이다.
/// 화면 모드는 [라이트]로 표시만 하고, 나머지 버튼은 서버를 부르지 않고 "준비 중인 기능입니다" 안내만 띄운다.
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(meProvider);
    ref.listen(meProvider, (_, next) {
      if (next.hasError) handleCommonError(context, next.error!);
    });
    // design_car: 제목과 본문을 같은 폭(960)으로 화면 가운데에 둔다
    return PageFrame(
      current: NavItem.settings,
      title: '설정',
      maxWidth: 960,
      child: me.when(
        loading: () => const Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        ),
        error: (_, _) => const SizedBox.shrink(),
        data: (m) => _SettingsBody(me: m),
      ),
    );
  }
}

/// [알림 받기]: 허용을 묻고 결과를 스낵바로 알린다 (D-370).
Future<void> enablePush(BuildContext context, WidgetRef ref) async {
  final status = await ref.read(pushProvider.notifier).enable();
  if (context.mounted) showMessage(context, pushStatusText(status));
}

/// "준비 중인 기능입니다" 안내 창. 서버를 부르지 않는다.
Future<void> showNotReady(BuildContext context, String feature) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: const WordText('준비 중인 기능입니다'),
    content: WordText('[$feature]은(는) 아직 사용할 수 없습니다.'),
    actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const WordText('확인'))],
  ),
);

class _SettingsBody extends ConsumerWidget {
  const _SettingsBody({required this.me});

  final Me me;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void notReady(String feature) => showNotReady(context, feature);
    final size = ref.watch(textSizeProvider);
    final push = ref.watch(pushProvider);
    void selectSize(TextSize? s) {
      if (s != null) ref.read(textSizeProvider.notifier).select(s);
    }

    // design_car: 맨 위 프로필 카드, 그 아래 구역마다 아이콘 머리가 달린 어두운 유리 카드. 넓으면 두 칸으로 놓는다
    final account = _Section('내 계정', Icons.person_outline_rounded, [
      _SettingRow(
        icon: Icons.badge_outlined,
        title: '닉네임',
        subtitle: me.name,
        action: EditIconButton(tooltip: '닉네임 변경', onPressed: () => notReady('닉네임 변경')),
      ),
      _SettingRow(icon: Icons.work_outline_rounded, title: '계정 유형', subtitle: me.isAdmin ? '관리자' : '사건 관계자'),
      _SettingRow(
        icon: Icons.key_rounded,
        title: '비밀번호',
        subtitle: '비밀번호는 변경 후 다시 로그인해야 합니다.',
        action: _SmallPill(label: '비밀번호 변경', onPressed: () => notReady('비밀번호 변경')),
      ),
    ]);
    final security = _Section('보안 설정', Icons.shield_outlined, [
      _SettingRow(
        icon: Icons.logout_rounded,
        title: '로그아웃',
        subtitle: '이 브라우저에서 로그아웃합니다.',
        action: _SmallPill(label: '로그아웃', onPressed: () => logout(context, ref)),
      ),
      _SettingRow(
        icon: Icons.delete_outline_rounded,
        title: '계정 삭제',
        subtitle: '계정을 삭제하면 되돌릴 수 없습니다.',
        danger: true,
        action: _SmallPill(label: '계정 삭제', danger: true, onPressed: () => notReady('계정 삭제')),
      ),
    ]);
    final display = _Section('환경 설정', Icons.tune_rounded, [
      // 화면 모드는 표시만 한다. 늘 [라이트]이고, [다크]를 누르면 안내만 띄운다
      _Choice(
        label: '화면 모드',
        child: RadioGroup<String>(
          groupValue: 'light',
          onChanged: (v) {
            if (v == 'dark') notReady('다크 모드');
          },
          child: Row(
            spacing: 14,
            children: [
              Expanded(
                child: _ModeButton(label: '라이트', dark: false, selected: true, onTap: () {}),
              ),
              Expanded(
                child: _ModeButton(label: '다크', dark: true, selected: false, onTap: () => notReady('다크 모드')),
              ),
            ],
          ),
        ),
      ),
      // 글자 크기는 [저장] 없이 바로 앱 전체에 적용되고 브라우저에 저장된다 (D-236)
      _Choice(
        label: '글자 크기',
        child: RadioGroup<TextSize>(
          groupValue: size,
          onChanged: selectSize,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in TextSize.values)
                _SizeOption(label: s.label, value: s, selected: s == size, onTap: () => selectSize(s)),
            ],
          ),
        ),
      ),
    ]);
    final notice = _Section('알림', Icons.notifications_none_rounded, [
      // 분석 완료 웹 푸시 (D-358, D-370). 허용하지 않았을 때만 [알림 받기]를 둔다
      _SettingRow(
        icon: Icons.notifications_active_outlined,
        title: '분석 완료 알림',
        subtitle: pushStatusText(push),
        action: push == PushStatus.off ? _SmallPill(label: '알림 받기', onPressed: () => enablePush(context, ref)) : null,
      ),
    ]);
    final service = _Section('서비스', Icons.support_agent_rounded, [
      for (final (label, icon) in [
        ('1:1 문의', Icons.chat_bubble_outline_rounded),
        ('공지사항', Icons.campaign_outlined),
        ('이용약관', Icons.description_outlined),
      ])
        _SettingRow(icon: icon, title: label, onTap: () => notReady(label)),
    ]);

    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: LayoutBuilder(
        builder: (context, c) {
          final wide = c.maxWidth >= 820;
          Widget pair(Widget a, Widget b) => wide
              ? IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 18,
                    children: [
                      Expanded(child: a),
                      Expanded(child: b),
                    ],
                  ),
                )
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 18, children: [a, b]);
          final blocks = <Widget>[
            _ProfileCard(me: me),
            pair(account, security),
            pair(
              display,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 18,
                children: [
                  notice,
                  Expanded(child: service),
                ],
              ),
            ),
          ];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 18,
            children: [
              for (final (i, b) in blocks.indexed)
                RiseIn(
                  delay: Duration(milliseconds: 70 * i),
                  child: b,
                ),
            ],
          );
        },
      ),
    );
  }
}

/// design_car: 맨 위 프로필 카드. 이름 첫 글자 얼굴, 이름, 아이디, 계정 유형 알약.
class _ProfileCard extends StatelessWidget {
  const _ProfileCard({required this.me});

  final Me me;

  @override
  Widget build(BuildContext context) {
    final letter = me.name.trim().isEmpty ? '?' : me.name.trim().characters.first;
    return DarkGlass(
      radius: 24,
      padding: const EdgeInsets.fromLTRB(26, 22, 26, 22),
      child: Row(
        spacing: 18,
        children: [
          Container(
            width: 64,
            height: 64,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFFF08BC4), Color(0xFFC92A85)],
              ),
              border: Border.all(color: const Color(0x66FFFFFF)),
              boxShadow: const [BoxShadow(color: Color(0x55C92A85), blurRadius: 22)],
            ),
            child: Text(
              letter,
              style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: Colors.white),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                WordText(
                  me.name,
                  style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: inkColor, height: 1.25),
                ),
                WordText('@${me.loginId}', style: const TextStyle(fontSize: 14, color: subColor)),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: const Color(0x24E06AAE),
              border: Border.all(color: const Color(0x59E06AAE)),
            ),
            child: WordText(
              me.isAdmin ? '관리자' : '사건 관계자',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: pointColor),
            ),
          ),
        ],
      ),
    );
  }
}

/// 아이콘 머리가 달린 유리 카드 구역.
class _Section extends StatelessWidget {
  const _Section(this.title, this.icon, this.children);

  final String title;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => DarkGlass(
    radius: 22,
    padding: const EdgeInsets.fromLTRB(22, 20, 22, 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          spacing: 10,
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), color: const Color(0x24E06AAE)),
              child: Icon(icon, size: 18, color: pointColor),
            ),
            WordText(
              title,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: inkColor),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...children,
      ],
    ),
  );
}

/// 설정 한 줄: 작은 아이콘 + 이름·설명 + 오른쪽 버튼. [onTap]이 있으면 줄 전체를 누르고 끝에 화살표를 둔다.
class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
    this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;
  final VoidCallback? onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
      child: Row(
        spacing: 14,
        children: [
          Icon(icon, size: 20, color: danger ? failColor : subColor),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                WordText(
                  title,
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: danger ? failColor : inkColor),
                ),
                if (subtitle case final s?)
                  WordText(s, style: const TextStyle(fontSize: 13, color: subColor, height: 1.45)),
              ],
            ),
          ),
          ?action,
          if (onTap != null) const Icon(Icons.chevron_right_rounded, color: noteColor),
        ],
      ),
    );
    final body = DecoratedBox(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: lineColor)),
      ),
      child: row,
    );
    return onTap == null ? body : InkWell(onTap: onTap, borderRadius: BorderRadius.circular(12), child: body);
  }
}

/// 작은 소제목 아래에 선택지를 두는 줄 (화면 모드·글자 크기).
class _Choice extends StatelessWidget {
  const _Choice({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 14, bottom: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        WordText(label, style: kickerStyle),
        child,
      ],
    ),
  );
}

/// 줄 끝의 작은 알약 버튼 (높이 36). [danger]면 빨간 테두리·글자.
class _SmallPill extends StatelessWidget {
  const _SmallPill({required this.label, required this.onPressed, this.danger = false});

  final String label;
  final VoidCallback onPressed;
  final bool danger;

  @override
  Widget build(BuildContext context) => OutlinedButton(
    onPressed: onPressed,
    style: OutlinedButton.styleFrom(
      minimumSize: const Size(0, 36),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      foregroundColor: danger ? failColor : inkColor,
      shape: const StadiumBorder(),
      backgroundColor: danger ? const Color(0x1AFF9A9A) : const Color(0x0FFFFFFF),
      side: BorderSide(color: danger ? failColor : const Color(0x40FFFFFF)),
    ),
    child: WordText(label),
  );
}

/// 화면 모드 그림 단추: 작은 화면 그림 + "◉ 이름". 고른 쪽은 파란 테두리 (표시만, D-291).
class _ModeButton extends StatelessWidget {
  const _ModeButton({required this.label, required this.dark, required this.selected, required this.onTap});

  final String label;
  final bool dark;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    Widget bar(double widthFactor, Color color) => FractionallySizedBox(
      widthFactor: widthFactor,
      alignment: Alignment.centerLeft,
      child: Container(
        height: 7,
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4)),
      ),
    );
    final stripe = dark ? lightSubColor : lightLineColor; // 그림 속 화면은 실제 밝은·어두운 모드를 흉내 낸다
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        decoration: BoxDecoration(
          color: glassFillColor,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: selected ? focusLineColor : hairColor, width: 1.5),
          boxShadow: selected ? const [BoxShadow(color: Color(0x40C92A85), blurRadius: 18)] : null,
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: 64,
              color: dark ? venomNightColor : Colors.white,
              padding: const EdgeInsets.all(14),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [bar(0.6, stripe), bar(0.85, stripe), bar(0.4, focusLineColor)],
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(4, 0, 14, 0),
              decoration: const BoxDecoration(
                border: Border(top: BorderSide(color: lineColor)),
              ),
              child: Row(
                children: [
                  Radio<String>(value: dark ? 'dark' : 'light', activeColor: focusLineColor),
                  WordText(label, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 글자 크기 알약 하나. 고른 것은 파란 테두리·글자, 아니면 회색 (#4A5568, 4.5:1 이상).
class _SizeOption extends StatelessWidget {
  const _SizeOption({required this.label, required this.value, required this.selected, required this.onTap});

  final String label;
  final TextSize value;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(999),
    child: Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.fromLTRB(6, 0, 18, 0),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: selected ? const Color(0x24E06AAE) : Colors.transparent,
        border: Border.all(color: selected ? focusLineColor : hairColor, width: 1.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Radio<TextSize>(value: value, activeColor: focusLineColor),
          WordText(
            label,
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: selected ? pointColor : subColor),
          ),
        ],
      ),
    ),
  );
}
