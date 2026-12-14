import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// #4230: a phone editor's bottom toolbar: glyphs over words, sharing the
/// width, each a full touch target, acting or opening a menu.
void main() {
  Finder key(String k) => find.byKey(ValueKey(k));

  late List<String> events;
  setUp(() => events = []);

  Widget bar() => Align(
    alignment: Alignment.bottomCenter,
    child: QuarkBottomToolbar(
      items: [
        QuarkBottomToolbarItem(
          id: 'text',
          icon: QuarkIcons.text_box,
          label: 'Text',
          selected: true,
          onPressed: () => events.add('text'),
        ),
        QuarkBottomToolbarItem(
          id: 'shape',
          icon: QuarkIcons.shapes,
          label: 'Shape',
          menuChildren: [
            MenuItemButton(
              key: const ValueKey('star'),
              onPressed: () => events.add('star'),
              child: const Text('Star'),
            ),
          ],
        ),
        const QuarkBottomToolbarItem(
          id: 'undo',
          icon: QuarkIcons.undo,
          label: 'Undo',
        ),
      ],
    ),
  );

  testBothViewports('the items share the width, each a full touch target', (
    tester,
    size,
  ) async {
    await pumpAt(tester, bar(), size: size);
    expect(tester.takeException(), isNull);
    final first = tester.getRect(key('bottom_toolbar_text')).width;
    for (final id in ['text', 'shape', 'undo']) {
      final rect = tester.getRect(key('bottom_toolbar_$id'));
      expect(rect.height, greaterThanOrEqualTo(QuarkBottomToolbar.minTarget));
      expect(rect.width, greaterThanOrEqualTo(QuarkBottomToolbar.minTarget));
      expect(rect.width, closeTo(first, 0.01), reason: 'evenly');
    }
    expect(tester.getRect(key('bottom_toolbar')).bottom, size.height);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
  });

  testWidgets('a tap acts, opens a menu, or does nothing when disabled', (
    tester,
  ) async {
    await pumpAt(tester, bar(), size: narrowViewport);
    await tester.tap(key('bottom_toolbar_text'));
    await tester.tap(key('bottom_toolbar_undo'));
    await tester.tap(key('bottom_toolbar_shape'));
    await tester.pumpAndSettle();
    await tester.tap(key('star'));
    await tester.pumpAndSettle();
    expect(events, ['text', 'star']);
  });

  testWidgets('a screen reader hears each as a button, selected or disabled', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpAt(tester, bar(), size: narrowViewport);
    expect(
      tester.getSemantics(key('bottom_toolbar_text')),
      isSemantics(
        label: 'Text',
        isButton: true,
        isEnabled: true,
        hasEnabledState: true,
        isSelected: true,
        hasSelectedState: true,
        hasTapAction: true,
      ),
    );
    expect(
      tester.getSemantics(key('bottom_toolbar_undo')),
      isSemantics(
        label: 'Undo',
        isButton: true,
        hasEnabledState: true,
        hasSelectedState: true,
      ),
    );
    semantics.dispose();
  });

  testLargeText('the words stay on one line', (tester, size) async {
    await pumpAt(tester, bar(), size: size);
    expect(tester.takeException(), isNull);
  });
}
