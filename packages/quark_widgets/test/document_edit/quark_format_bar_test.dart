import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const keys = [
    'format_bar_undo',
    'format_bar_bold',
    'format_bar_italic',
    'format_bar_heading',
    'format_bar_list',
    'format_bar_redo',
    'format_bar_done',
  ];

  QuarkFormatBar bar(List<String> log, {bool bold = false}) => QuarkFormatBar(
    onUndo: () => log.add('undo'),
    onRedo: () => log.add('redo'),
    onBold: () => log.add('bold'),
    onItalic: () => log.add('italic'),
    onHeading: () => log.add('heading'),
    onList: () => log.add('list'),
    onDone: () => log.add('done'),
    bold: bold,
  );

  /// The bar pinned to the bottom of a screen, the way an editor places it.
  Widget pinned(Widget bar) => Column(children: [const Spacer(), bar]);

  testBothViewports('every button fits and is at least a 44dp target', (
    tester,
    size,
  ) async {
    await pumpAt(tester, pinned(bar([])), size: size);
    for (final key in keys) {
      final rect = tester.getRect(find.byKey(ValueKey(key)));
      expect(rect.width, greaterThanOrEqualTo(44), reason: key);
      expect(rect.height, greaterThanOrEqualTo(44), reason: key);
      expect(rect.left, greaterThanOrEqualTo(0), reason: key);
      expect(rect.right, lessThanOrEqualTo(size.width), reason: key);
    }
    expect(tester.takeException(), isNull);
  });

  testBothViewports('it rides above the keyboard inset', (tester, size) async {
    const keyboard = 300.0;
    await pumpAt(
      tester,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(viewInsets: const EdgeInsets.only(bottom: keyboard)),
          child: pinned(bar([])),
        ),
      ),
      size: size,
      scaffold: false,
    );
    for (final key in keys) {
      expect(
        tester.getRect(find.byKey(ValueKey(key))).bottom,
        lessThanOrEqualTo(size.height - keyboard),
        reason: key,
      );
    }
  });

  testWidgets('each button reports its own action', (tester) async {
    final log = <String>[];
    await pumpAt(tester, pinned(bar(log)), size: narrowViewport);
    for (final key in keys) {
      await tester.tap(find.byKey(ValueKey(key)));
    }
    expect(log, ['undo', 'bold', 'italic', 'heading', 'list', 'redo', 'done']);
  });

  testWidgets('a null callback disables its button and no Done hides it', (
    tester,
  ) async {
    await pumpAt(
      tester,
      pinned(
        const QuarkFormatBar(
          onUndo: null,
          onRedo: null,
          onBold: null,
          onItalic: null,
          onHeading: null,
          onList: null,
        ),
      ),
      size: narrowViewport,
    );
    expect(find.byKey(const ValueKey('format_bar_done')), findsNothing);
    expect(
      tester
          .widget<QuarkBarIconButton>(
            find.byKey(const ValueKey('format_bar_undo')),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('an active style reads as selected', (tester) async {
    await pumpAt(tester, pinned(bar([], bold: true)), size: narrowViewport);
    final bold = tester.widget<QuarkBarIconButton>(
      find.byKey(const ValueKey('format_bar_bold')),
    );
    final italic = tester.widget<QuarkBarIconButton>(
      find.byKey(const ValueKey('format_bar_italic')),
    );
    expect(bold.selected, isTrue);
    expect(italic.selected, isFalse);
  });
}
