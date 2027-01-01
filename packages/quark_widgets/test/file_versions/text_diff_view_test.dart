import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The line diff view: its header, the marker and wash on each kind of row,
/// the folded gap, the no-differences state, and long lines on a phone.
void main() {
  const lines = [
    TextDiffLine(
      kind: TextDiffKind.unchanged,
      text: 'title',
      oldNumber: 1,
      newNumber: 1,
    ),
    TextDiffLine(kind: TextDiffKind.removed, text: 'old line', oldNumber: 2),
    TextDiffLine(kind: TextDiffKind.added, text: 'new line', newNumber: 2),
    TextDiffLine(kind: TextDiffKind.added, text: 'another', newNumber: 3),
    TextDiffLine.gap(12),
  ];

  Future<void> pumpView(
    WidgetTester tester, {
    Size size = wideViewport,
    Brightness brightness = Brightness.dark,
    List<TextDiffLine> items = lines,
  }) => pumpAt(
    tester,
    TextDiffView(lines: items, beforeLabel: 'Oct 9', afterLabel: 'Now'),
    size: size,
    brightness: brightness,
  );

  testBothViewports('names both sides and counts the changes', (
    tester,
    size,
  ) async {
    await pumpView(tester, size: size);

    expect(find.text('− Oct 9'), findsOneWidget);
    expect(find.text('+ Now'), findsOneWidget);
    expect(find.text('1 line removed, 2 added'), findsOneWidget);
    expect(find.byKey(const ValueKey('text_diff_same')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('marks each row in its text, not only its color', (
    tester,
    size,
  ) async {
    await pumpView(tester, size: size);

    expect(find.text('  title'), findsOneWidget);
    expect(find.text('− old line'), findsOneWidget);
    expect(find.text('+ new line'), findsOneWidget);
    expect(find.text('12 unchanged lines'), findsOneWidget);
    for (var i = 0; i < lines.length; i++) {
      expect(find.byKey(ValueKey('text_diff_line_$i')), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  for (final (label, brightness) in [
    ('dark', Brightness.dark),
    ('light', Brightness.light),
  ]) {
    testWidgets('$label: added and removed lines take token colors', (
      tester,
    ) async {
      await pumpView(tester, brightness: brightness);

      final tokens = QuarkThemeColor.classic.tokensFor(brightness);
      expect(
        tester.widget<Text>(find.text('− old line')).style?.color,
        tokens.error,
      );
      expect(
        tester.widget<Text>(find.text('+ new line')).style?.color,
        tokens.success,
      );
    });
  }

  testBothViewports('says so when the two are the same', (tester, size) async {
    await pumpView(tester, size: size, items: const []);

    expect(find.byKey(const ValueKey('text_diff_same')), findsOneWidget);
    expect(
      find.text('No differences. Both versions hold the same text.'),
      findsOneWidget,
    );
    expect(find.textContaining('removed'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('wraps a long line and scrolls a long diff', (
    tester,
    size,
  ) async {
    await pumpView(
      tester,
      size: size,
      items: [
        for (var i = 0; i < 400; i++)
          TextDiffLine(
            kind: TextDiffKind.added,
            text: 'a line nobody broke ' * 20,
            newNumber: i + 100000,
          ),
      ],
    );

    expect(find.text('0 lines removed, 400 added'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testLargeText('lays out without clipping', (tester, size) async {
    await pumpView(tester, size: size);

    expect(tester.takeException(), isNull);
  });
}
