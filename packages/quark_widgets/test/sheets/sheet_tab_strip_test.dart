import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The sheet tabs under the spreadsheet editor (#1745). Worth guarding: which
/// gesture selects and which opens the menu, which entries are disabled at
/// the edges, that every callback carries the right index, and that 64 tabs
/// fit a narrow phone.
void main() {
  final events = <String>[];

  setUp(events.clear);

  SheetTabStrip strip(List<String> names, {int selectedIndex = 0}) =>
      SheetTabStrip(
        tabNames: names,
        selectedIndex: selectedIndex,
        onSelect: (i) => events.add('select $i'),
        onAdd: () => events.add('add'),
        onRename: (i) => events.add('rename $i'),
        onDuplicate: (i) => events.add('duplicate $i'),
        onMoveLeft: (i) => events.add('move_left $i'),
        onMoveRight: (i) => events.add('move_right $i'),
        onDelete: (i) => events.add('delete $i'),
      );

  const three = ['Sheet 1', 'Budget', 'Notes'];

  Finder tab(int index) => find.byKey(ValueKey('sheet_tab_$index'));
  Finder entry(String action) => find.byKey(ValueKey('sheet_tab_menu_$action'));

  bool isEnabled(WidgetTester tester, String action) =>
      tester.widget<PopupMenuItem<VoidCallback>>(entry(action)).enabled;

  testBothViewports('shows the add button and one tab per sheet', (
    tester,
    size,
  ) async {
    await pumpAt(tester, strip(three), size: size);

    expect(find.byKey(const ValueKey('sheet_tab_add')), findsOneWidget);
    for (var i = 0; i < three.length; i++) {
      expect(tab(i), findsOneWidget);
      expect(find.text(three[i]), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('the add button calls onAdd', (tester) async {
    await pumpAt(tester, strip(three));

    await tester.tap(find.byKey(const ValueKey('sheet_tab_add')));

    expect(events, ['add']);
  });

  testWidgets('tapping an unselected tab selects it', (tester) async {
    await pumpAt(tester, strip(three));

    await tester.tap(tab(1));
    await tester.pumpAndSettle();

    expect(events, ['select 1']);
    expect(entry('rename'), findsNothing);
  });

  testWidgets('tapping the selected tab opens its menu', (tester) async {
    await pumpAt(tester, strip(three, selectedIndex: 1));

    await tester.tap(tab(1));
    await tester.pumpAndSettle();

    expect(events, isEmpty);
    for (final action in [
      'rename',
      'duplicate',
      'move_left',
      'move_right',
      'delete',
    ]) {
      expect(isEnabled(tester, action), isTrue, reason: action);
    }
    expect(tester.takeException(), isNull);
  });

  Finder menuButton(int index) =>
      find.byKey(ValueKey('sheet_tab_menu_button_$index'));

  testWidgets('every tab has its own menu button', (tester) async {
    await pumpAt(tester, strip(three, selectedIndex: 1));

    for (var i = 0; i < three.length; i++) {
      expect(
        find.descendant(of: tab(i), matching: menuButton(i)),
        findsOneWidget,
      );
      expect(tester.widget<IconButton>(menuButton(i)).tooltip, 'Sheet options');
    }
    expect(find.byTooltip('Sheet options'), findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('every tab is 160 wide, button pinned to its right edge', (
    tester,
  ) async {
    await pumpAt(
      tester,
      strip(['A', 'Quarterly summary ' * 10], selectedIndex: 1),
    );
    await tester.ensureVisible(tab(0));
    await tester.pumpAndSettle();

    double gap(int i) =>
        tester.getTopRight(tab(i)).dx - tester.getTopRight(menuButton(i)).dx;

    for (final i in [0, 1]) {
      expect(tester.getSize(tab(i)).width, 160);
      // A 24px glyph box in a 48dp touch target.
      expect(
        tester.getSize(
          find.descendant(of: menuButton(i), matching: find.byType(Material)),
        ),
        const Size(24, 24),
      );
      expect(tester.getSize(menuButton(i)), const Size.square(48));
    }
    expect(gap(0), gap(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long name is cut short on one line', (tester) async {
    final long = 'Quarterly summary ' * 10;
    await pumpAt(tester, strip([long]));

    final label = tester.widget<Text>(find.text(long));
    expect(label.overflow, TextOverflow.ellipsis);
    expect(label.maxLines, 1);
    expect(
      tester.getTopRight(find.text(long)).dx,
      lessThanOrEqualTo(tester.getTopLeft(menuButton(0)).dx),
    );
    expect(tester.takeException(), isNull);
  });

  // #4229: on a phone the tabs are chips; rename and delete are a long press.
  group('on a phone', () {
    testWidgets('tabs are chips with no menu button, add after them', (
      tester,
    ) async {
      await pumpAt(tester, strip(three), size: narrowViewport);

      expect(find.byTooltip('Sheet options'), findsNothing);
      expect(tester.getSize(tab(0)).width, lessThan(160));
      final add = find.byKey(const ValueKey('sheet_tab_add'));
      expect(tester.getTopRight(add).dx, narrowViewport.width);
      expect(
        tester.getTopLeft(add).dx,
        greaterThan(tester.getTopRight(tab(0)).dx),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping the selected chip opens no menu', (tester) async {
      await pumpAt(tester, strip(three), size: narrowViewport);

      await tester.tap(tab(0));
      await tester.pumpAndSettle();
      await tester.tap(tab(1));
      await tester.pumpAndSettle();

      expect(entry('rename'), findsNothing);
      expect(events, ['select 0', 'select 1']);
    });

    for (final action in ['rename', 'delete']) {
      testWidgets('long-press then $action calls back with the index', (
        tester,
      ) async {
        await pumpAt(tester, strip(three), size: narrowViewport);

        await tester.longPress(tab(1));
        await tester.pumpAndSettle();
        await tester.tap(entry(action));
        await tester.pumpAndSettle();

        expect(events, ['$action 1']);
      });
    }

    testWidgets('a long name is cut short on one line', (tester) async {
      final long = 'Quarterly summary ' * 10;
      await pumpAt(tester, strip([long]), size: narrowViewport);

      final label = tester.widget<Text>(find.text(long));
      expect(label.overflow, TextOverflow.ellipsis);
      expect(label.maxLines, 1);
      expect(tester.getSize(tab(0)).width, lessThanOrEqualTo(200));
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('the selected tab menu button opens its menu', (tester) async {
    await pumpAt(tester, strip(three));

    await tester.tap(menuButton(0));
    await tester.pumpAndSettle();

    expect(isEnabled(tester, 'move_left'), isFalse);
    expect(isEnabled(tester, 'move_right'), isTrue);
    await tester.tap(entry('move_left'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(events, isEmpty);
    await tester.tap(entry('rename'));
    await tester.pumpAndSettle();

    expect(events, ['rename 0']);
  });

  testWidgets('an unselected tab menu button opens its menu only', (
    tester,
  ) async {
    await pumpAt(tester, strip(three));
    await tester.ensureVisible(menuButton(2));
    await tester.pumpAndSettle();

    await tester.tap(menuButton(2));
    await tester.pumpAndSettle();

    expect(isEnabled(tester, 'move_right'), isFalse);
    expect(isEnabled(tester, 'move_left'), isTrue);
    await tester.tap(entry('duplicate'));
    await tester.pumpAndSettle();

    expect(events, ['duplicate 2']);
  });

  for (final (action, expected) in [
    ('rename', 'rename 2'),
    ('duplicate', 'duplicate 2'),
    ('move_left', 'move_left 2'),
    ('delete', 'delete 2'),
  ]) {
    testWidgets('long-press then $action calls back with the index', (
      tester,
    ) async {
      await pumpAt(tester, strip(three));

      await tester.ensureVisible(tab(2));
      await tester.pumpAndSettle();
      await tester.longPress(tab(2));
      await tester.pumpAndSettle();
      await tester.tap(entry(action));
      await tester.pumpAndSettle();

      expect(events, [expected]);
      expect(entry(action), findsNothing);
    });
  }

  testWidgets('move right calls back with the index', (tester) async {
    await pumpAt(tester, strip(three));

    await tester.tap(tab(0));
    await tester.pumpAndSettle();
    await tester.tap(entry('move_right'));
    await tester.pumpAndSettle();

    expect(events, ['move_right 0']);
  });

  testWidgets('only one tab: delete and both moves are disabled', (
    tester,
  ) async {
    await pumpAt(tester, strip(const ['Sheet 1']));
    expect(find.byKey(const ValueKey('sheet_tab_add')), findsOneWidget);

    await tester.tap(tab(0));
    await tester.pumpAndSettle();

    expect(isEnabled(tester, 'delete'), isFalse);
    expect(isEnabled(tester, 'move_left'), isFalse);
    expect(isEnabled(tester, 'move_right'), isFalse);
    expect(isEnabled(tester, 'rename'), isTrue);
    expect(isEnabled(tester, 'duplicate'), isTrue);
  });

  testBothViewports('64 long-named tabs scroll, and the selected one shows', (
    tester,
    size,
  ) async {
    final names = [for (var i = 1; i <= 64; i++) 'Quarterly summary $i' * 3];
    await pumpAt(tester, strip(names, selectedIndex: 63), size: size);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(tab(63).hitTestable(), findsOneWidget);
    expect(tab(0).hitTestable(), findsNothing);
  });

  testBothViewports('a newly selected off-screen tab is scrolled into view', (
    tester,
    size,
  ) async {
    final names = [for (var i = 1; i <= 64; i++) 'Sheet $i'];
    await pumpAt(tester, strip(names), size: size);
    expect(tab(40).hitTestable(), findsNothing);

    await pumpAt(tester, strip(names, selectedIndex: 40), size: size);
    await tester.pumpAndSettle();

    expect(tab(40).hitTestable(), findsOneWidget);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: the selected tab text uses the tokens', (
      tester,
    ) async {
      await pumpAt(tester, strip(three), brightness: brightness);

      final selected = tester.widget<Text>(find.text('Sheet 1'));
      final other = tester.widget<Text>(find.text('Budget'));
      expect(selected.style?.color, tokens.foreground);
      expect(other.style?.color, tokens.mutedForeground);
    });
  }

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(
      tester,
      Center(child: strip(const ['Sheet 1', 'Sheet 2'])),
      size: size,
    );

    expect(tester.getSize(tab(0)).height, greaterThanOrEqualTo(48));
    if (size == wideViewport) {
      expect(tester.getSize(menuButton(0)).height, greaterThanOrEqualTo(48));
    }
    await expectTapTargetGuidelines(tester);
  });

  testBothViewports('tells a screen reader which tab is selected', (
    tester,
    size,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpAt(tester, strip(three, selectedIndex: 1), size: size);

    expect(
      tester.getSemantics(tab(1)),
      isSemantics(
        label: 'Budget',
        isSelected: true,
        isButton: true,
        hasTapAction: true,
      ),
    );
    expect(
      tester.getSemantics(tab(0)),
      isSemantics(label: 'Sheet 1', isSelected: false, isButton: true),
    );
    handle.dispose();
  });

  // #2606: the tab names grow past the 49 pixel strip.
  testLargeText('fits its tab names', (tester, size) async {
    await pumpAt(
      tester,
      Align(alignment: Alignment.bottomCenter, child: strip(three)),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expectNoClippedText(tester);
    await expectTapTargetGuidelines(tester);
  });

  group('read-only', () {
    SheetTabStrip readOnly({int selectedIndex = 0}) => SheetTabStrip.readOnly(
      tabNames: three,
      selectedIndex: selectedIndex,
      onSelect: (i) => events.add('select $i'),
    );

    testBothViewports('shows the tabs with no add button or menu buttons', (
      tester,
      size,
    ) async {
      await pumpAt(tester, readOnly(), size: size);

      expect(find.byKey(const ValueKey('sheet_tab_add')), findsNothing);
      for (var i = 0; i < three.length; i++) {
        expect(tab(i), findsOneWidget);
        expect(find.byKey(ValueKey('sheet_tab_menu_button_$i')), findsNothing);
      }
      expect(tester.takeException(), isNull);
    });

    testBothViewports('a tap or a long press only selects', (
      tester,
      size,
    ) async {
      await pumpAt(tester, readOnly(selectedIndex: 1), size: size);

      await tester.tap(tab(2));
      await tester.tap(tab(1));
      await tester.longPress(tab(0));
      await tester.pumpAndSettle();

      expect(events, ['select 2', 'select 1', 'select 0']);
      expect(entry('rename'), findsNothing);
    });
  });
}
