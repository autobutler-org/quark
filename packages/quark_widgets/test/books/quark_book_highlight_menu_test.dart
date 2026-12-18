import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Floating highlight edit menu (`QuarkBookHighlightMenu`, #4870): four color
/// swatches plus Note, Copy, and Remove, staying inside the viewport at 360dp.
void main() {
  testWidgets('emits every documented key and fires each callback once', (
    tester,
  ) async {
    final colors = <BookHighlightColor>[];
    final events = <String>[];
    await pumpAt(
      tester,
      Center(
        child: QuarkBookHighlightMenu(
          selectedColor: BookHighlightColor.yellow,
          onColorSelected: colors.add,
          onNote: () => events.add('note'),
          onCopy: () => events.add('copy'),
          onRemove: () => events.add('remove'),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('book_highlight_menu')), findsOneWidget);
    expect(find.byIcon(QuarkIcons.check), findsOneWidget);

    for (final color in BookHighlightColor.values) {
      final key = ValueKey('book_highlight_color_${color.name}');
      expect(find.byKey(key), findsOneWidget);
      await tester.tap(find.byKey(key));
      await tester.pump();
    }
    expect(colors, BookHighlightColor.values);

    for (final id in ['note', 'copy', 'remove']) {
      final key = ValueKey('book_highlight_action_$id');
      expect(find.byKey(key), findsOneWidget);
      await tester.tap(find.byKey(key));
      await tester.pump();
    }
    expect(events, ['note', 'copy', 'remove']);
  });

  testBothViewports('stays inside viewport for edge anchors without overflow', (
    tester,
    size,
  ) async {
    final anchors = [
      const Rect.fromLTWH(8, 8, 90, 22),
      Rect.fromLTWH(size.width - 98, 8, 90, 22),
      Rect.fromLTWH(8, size.height - 40, 90, 22),
      Rect.fromLTWH(size.width - 98, size.height - 40, 90, 22),
    ];
    for (final anchor in anchors) {
      await pumpAt(
        tester,
        Stack(
          fit: StackFit.expand,
          children: [
            QuarkBookHighlightMenu(
              selectedColor: BookHighlightColor.blue,
              anchorRect: anchor,
              onColorSelected: (_) {},
              onNote: () {},
              onCopy: () {},
              onRemove: () {},
            ),
          ],
        ),
        size: size,
      );

      expect(tester.takeException(), isNull);
      final rect = tester.getRect(
        find.byKey(const ValueKey('book_highlight_menu')),
      );
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(size.width));
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(size.height));
      expect(rect.overlaps(anchor), isFalse);
    }
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: surface uses theme tokens', (tester) async {
      await pumpAt(
        tester,
        Center(
          child: QuarkBookHighlightMenu(
            selectedColor: BookHighlightColor.pink,
            onColorSelected: (_) {},
            onNote: () {},
            onCopy: () {},
            onRemove: () {},
          ),
        ),
        brightness: brightness,
      );
      expect(tester.takeException(), isNull);
      final material = tester.widget<Material>(
        find.byKey(const ValueKey('book_highlight_menu')),
      );
      expect(material.color, tokens.card);
    });
  }

  testWidgets('every color swatch carries a semantic label and tooltip', (
    tester,
  ) async {
    await pumpAt(
      tester,
      Center(
        child: QuarkBookHighlightMenu(
          selectedColor: BookHighlightColor.green,
          onColorSelected: (_) {},
          onNote: () {},
          onCopy: () {},
          onRemove: () {},
        ),
      ),
    );
    for (final color in BookHighlightColor.values) {
      expect(find.byTooltip(color.label), findsOneWidget);
      expect(find.bySemanticsLabel('${color.label} highlight'), findsOneWidget);
    }
  });
}
