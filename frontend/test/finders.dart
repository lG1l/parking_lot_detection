import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 화면 글자는 [WordText]가 단어 중간 줄바꿈을 막으려고 U+2060(단어 결합 문자)을 끼워 넣는다 (design_car).
/// 테스트는 그 문자를 빼고 비교한다. [find.text]·[find.textContaining] 대신 쓴다.
String? _plain(Widget w) {
  final s = switch (w) {
    Text(:final data, :final textSpan) => data ?? textSpan?.toPlainText(),
    EditableText(:final controller) => controller.text,
    // 롤링 숫자 제목처럼 글자를 칸마다 나눠 그리고 한 줄 이름을 단 곳
    Semantics(:final excludeSemantics, :final properties) when excludeSemantics => properties.label,
    _ => null,
  };
  return s?.replaceAll('⁠', '');
}

Finder findText(String text, {bool skipOffstage = true}) =>
    find.byWidgetPredicate((w) => _plain(w) == text, description: 'text "$text"', skipOffstage: skipOffstage);

Finder findTextContaining(Pattern pattern, {bool skipOffstage = true}) => find.byWidgetPredicate(
  (w) {
    final s = _plain(w);
    return s != null && s.contains(pattern);
  },
  description: 'text containing $pattern',
  skipOffstage: skipOffstage,
);

/// [find.widgetWithText] 대신 쓴다. 버튼은 `.icon` 생성자가 만든 하위 클래스도 같은 버튼으로 본다.
Finder findWidgetWithText(Type type, String text, {bool skipOffstage = true}) => find.ancestor(
  of: findText(text, skipOffstage: skipOffstage),
  matching: find.byWidgetPredicate(
    (w) => switch (type) {
      const (FilledButton) => w is FilledButton,
      const (OutlinedButton) => w is OutlinedButton,
      const (TextButton) => w is TextButton,
      const (ElevatedButton) => w is ElevatedButton,
      _ => w.runtimeType == type,
    },
    description: '$type',
  ),
);
