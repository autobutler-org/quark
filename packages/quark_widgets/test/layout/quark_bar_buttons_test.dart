import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/keyboard.dart';
import '../support/pump.dart';

void main() {
  group('QuarkBarIconButton', () {
    const key = ValueKey('select');

    Widget button({
      VoidCallback? onPressed,
      bool isBusy = false,
      bool destructive = false,
      bool? selected,
    }) => Center(
      child: QuarkBarIconButton(
        key: key,
        icon: QuarkIcons.check_circle_outline,
        tooltip: 'Select',
        onPressed: onPressed,
        isBusy: isBusy,
        destructive: destructive,
        selected: selected,
      ),
    );

    RenderParagraph glyph(WidgetTester tester) => tester.renderObject(
      find.descendant(of: find.byKey(key), matching: find.byType(RichText)),
    );

    testBothViewports('is one fixed square with an 18px glyph', (
      tester,
      size,
    ) async {
      await pumpAt(tester, button(onPressed: () {}), size: size);

      expect(
        tester.getSize(
          find.descendant(of: find.byKey(key), matching: find.byType(Material)),
        ),
        const Size.square(QuarkBarIconButton.size),
      );
      expect(glyph(tester).text.style!.fontSize, QuarkBarIconButton.glyphSize);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a destructive action wears the error token', (tester) async {
      await pumpAt(tester, button(onPressed: () {}, destructive: true));

      expect(glyph(tester).text.style!.color, QuarkTokens.dark.error);
    });

    testWidgets('is disabled, not hidden, without a callback', (tester) async {
      await pumpAt(tester, button(), size: narrowViewport);

      expect(find.byKey(key), findsOneWidget);
      expect(glyph(tester).text.style!.color, QuarkTokens.dark.mutedForeground);
    });

    testWidgets('spins and refuses taps while busy', (tester) async {
      var presses = 0;
      await pumpAt(tester, button(onPressed: () => presses++, isBusy: true));

      expect(find.byType(QuarkLoader), findsOneWidget);
      expect(find.byIcon(QuarkIcons.check_circle_outline), findsNothing);

      await tester.tap(find.byKey(key), warnIfMissed: false);
      await tester.pump();

      expect(presses, 0);
    });

    testBothViewports('takes a 48dp touch target around its 36px visual', (
      tester,
      size,
    ) async {
      var presses = 0;
      await pumpAt(tester, button(onPressed: () => presses++), size: size);

      expect(find.byTooltip('Select'), findsOneWidget);
      expect(
        tester.getSize(find.byKey(key)),
        const Size.square(QuarkBarIconButton.tapTargetSize),
      );
      // A tap in the margin, outside the visual, still lands.
      await tester.tapAt(
        tester.getTopLeft(find.byKey(key)) + const Offset(2, 2),
      );
      await tester.pump();
      expect(presses, 1);
      await expectTapTargetGuidelines(tester);
    });

    testBothViewports('a toggle that is on wears the primary tint', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        button(onPressed: () {}, selected: true),
        size: size,
      );

      final tokens = QuarkTokens.dark;
      expect(glyph(tester).text.style!.color, tokens.primary);
      final material = tester.widget<Material>(
        find.descendant(of: find.byKey(key), matching: find.byType(Material)),
      );
      expect(material.color, tokens.primary.withValues(alpha: 0.12));
      expect(tester.takeException(), isNull);
    });

    testWidgets('tells a screen reader whether a toggle is on', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpAt(tester, button(onPressed: () {}, selected: false));
      expect(
        tester.getSemantics(find.byKey(key)),
        isSemantics(isButton: true, hasSelectedState: true, isSelected: false),
      );

      await pumpAt(tester, button(onPressed: () {}, selected: true));
      expect(
        tester.getSemantics(find.byKey(key)),
        isSemantics(hasSelectedState: true, isSelected: true),
      );
      handle.dispose();
    });

    testWidgets('a plain action is not a toggle', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpAt(tester, button(onPressed: () {}));
      expect(
        tester.getSemantics(find.byKey(key)),
        isSemantics(hasSelectedState: false),
      );
      handle.dispose();
    });

    // #2604: the button's own border replaced the theme's focus outline, so on
    // its input fill a keyboard user could not see it was focused.
    testWidgets('wears the focus outline while focused', (tester) async {
      await pumpAt(tester, button(onPressed: () {}));
      expect(buttonSide(tester, find.byKey(key)).width, lessThan(2));

      await tabTo(tester, find.byKey(key));

      final side = buttonSide(tester, find.byKey(key));
      expect(side.color, QuarkTokens.dark.focus);
      expect(side.width, 2);
    });
  });

  /// The one bar button that opens a menu (#4103): an icon button or a chip
  /// toggling a `MenuAnchor`.
  group('QuarkBarMenuButton', () {
    const buttonKey = ValueKey('thing_menu');
    const itemKey = ValueKey('thing_menu_item');

    Widget menu({
      String? label,
      bool? selected,
      bool enabled = true,
      bool isBusy = false,
      VoidCallback? onItem,
    }) => Align(
      alignment: Alignment.topLeft,
      child: QuarkBarMenuButton(
        buttonKey: buttonKey,
        icon: QuarkIcons.download_outlined,
        tooltip: 'Thing menu',
        label: label,
        selected: selected,
        enabled: enabled,
        isBusy: isBusy,
        keepLabel: true,
        menuChildren: [
          MenuItemButton(
            key: itemKey,
            onPressed: onItem ?? () {},
            child: const Text('Do the thing'),
          ),
        ],
      ),
    );

    testBothViewports('an icon button opens and closes its menu', (
      tester,
      size,
    ) async {
      await pumpAt(tester, menu(), size: size);
      expect(tester.widget(find.byKey(buttonKey)), isA<QuarkBarIconButton>());
      expect(find.byKey(itemKey), findsNothing);

      await tester.tap(find.byKey(buttonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(itemKey), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(buttonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(itemKey), findsNothing);
    });

    testBothViewports('a label makes a chip whose menu meets its edge', (
      tester,
      size,
    ) async {
      await pumpAt(tester, menu(label: 'Export'), size: size);
      expect(tester.widget(find.byKey(buttonKey)), isA<QuarkBarChip>());
      expect(find.text('Export'), findsOneWidget);
      expect(
        tester.widget<MenuAnchor>(find.byType(MenuAnchor)).alignmentOffset,
        QuarkBarIconButton.menuAnchorOffset,
      );

      await tester.tap(find.byKey(buttonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(itemKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('choosing an entry runs it and closes the menu', (
      tester,
    ) async {
      var chosen = 0;
      await pumpAt(tester, menu(onItem: () => chosen++));
      await tester.tap(find.byKey(buttonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(itemKey));
      await tester.pumpAndSettle();

      expect(chosen, 1);
      expect(find.byKey(itemKey), findsNothing);
    });

    testWidgets('selected tints the icon button and the chip', (tester) async {
      await pumpAt(tester, menu(selected: true));
      expect(
        tester.widget<QuarkBarIconButton>(find.byKey(buttonKey)).selected,
        isTrue,
      );

      await pumpAt(tester, menu(label: 'Person', selected: true));
      expect(tester.widget<QuarkBarChip>(find.byKey(buttonKey)).active, isTrue);
    });

    testWidgets('disabled refuses to open', (tester) async {
      await pumpAt(tester, menu(enabled: false));
      expect(
        tester.widget<QuarkBarIconButton>(find.byKey(buttonKey)).onPressed,
        isNull,
      );
      await tester.tap(find.byKey(buttonKey), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byKey(itemKey), findsNothing);
    });

    testWidgets('busy shows a spinner in the icon button', (tester) async {
      await pumpAt(tester, menu(isBusy: true));
      expect(
        tester.widget<QuarkBarIconButton>(find.byKey(buttonKey)).isBusy,
        isTrue,
      );
      expect(
        find.descendant(
          of: find.byKey(buttonKey),
          matching: find.byType(QuarkLoader),
        ),
        findsOneWidget,
      );
    });

    testWidgets('forwards badge to the icon button', (tester) async {
      const badgeKey = ValueKey('menu_dot');
      await pumpAt(
        tester,
        const QuarkBarMenuButton(
          buttonKey: buttonKey,
          icon: QuarkIcons.more_vert,
          tooltip: 'More',
          badge: Badge(key: badgeKey, smallSize: 8),
          menuChildren: [],
        ),
      );
      expect(find.byKey(badgeKey), findsOneWidget);
    });
  });

  group('QuarkBarSegmentedToggle', () {
    Widget toggle(String selectedId, ValueChanged<String> onSelected) => Center(
      child: QuarkBarSegmentedToggle(
        segments: const [
          QuarkBarSegment(
            id: 'list',
            icon: QuarkIcons.view_list_rounded,
            label: 'List',
          ),
          QuarkBarSegment(
            id: 'grid',
            icon: QuarkIcons.grid_view,
            label: 'Grid',
          ),
        ],
        selectedId: selectedId,
        onSelected: onSelected,
      ),
    );

    testBothViewports('reports the segment the user chose', (
      tester,
      size,
    ) async {
      final chosen = <String>[];
      await pumpAt(tester, toggle('list', chosen.add), size: size);

      await tester.tap(find.byKey(const ValueKey('bar_segment_grid')));
      await tester.pump();

      expect(chosen, ['grid']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ignores a tap on the segment already on', (tester) async {
      final chosen = <String>[];
      await pumpAt(tester, toggle('list', chosen.add));

      await tester.tap(find.byKey(const ValueKey('bar_segment_list')));
      await tester.pump();

      expect(chosen, isEmpty);
    });

    testWidgets('stands as tall as a bar icon button', (tester) async {
      await pumpAt(tester, toggle('grid', (_) {}), size: narrowViewport);

      for (final id in const ['list', 'grid']) {
        final segment = find.ancestor(
          of: find.byKey(ValueKey('bar_segment_$id')),
          matching: find.byType(TextButton),
        );
        expect(
          tester
              .getSize(
                find.descendant(of: segment, matching: find.byType(Material)),
              )
              .height,
          QuarkBarIconButton.size,
        );
        expect(
          tester.getSize(segment).height,
          QuarkBarIconButton.tapTargetSize,
        );
      }
      expect(find.byTooltip('Grid'), findsOneWidget);
    });

    testBothViewports('meets the tap target guidelines', (tester, size) async {
      await pumpAt(tester, toggle('list', (_) {}), size: size);

      await expectTapTargetGuidelines(tester);
    });

    testWidgets('announces which segment is on', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpAt(tester, toggle('grid', (_) {}));

      expect(
        tester.getSemantics(find.byKey(const ValueKey('bar_segment_grid'))),
        isSemantics(
          label: 'Grid',
          isButton: true,
          isSelected: true,
          hasSelectedState: true,
          isInMutuallyExclusiveGroup: true,
          hasTapAction: true,
          hasFocusAction: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          tooltip: 'Grid',
        ),
      );
      handle.dispose();
    });

    // #2606: the labels grow past the 36 pixel bar height instead of being cut.
    testLargeText('fits its labels', (tester, size) async {
      await pumpAt(tester, toggle('list', (_) {}), size: size);

      expect(tester.takeException(), isNull);
      expectNoClippedText(tester);
      await expectTapTargetGuidelines(tester);
    });
  });
}
