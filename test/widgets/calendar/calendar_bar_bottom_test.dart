import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/widgets/calendar/calendar_bar_bottom.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart';

/// #2603, #2605: the Calendar's second bar row is labeled 48dp targets in
/// every view, collapsed to its menu or spread out. Outside Upcoming the
/// title is one of them, the button that goes to a date (#4865).
void main() {
  final anchor = DateTime(2026, 9, 29);

  for (final size in const [narrowViewport, wideViewport]) {
    for (final view in CalendarBarBottom.order) {
      testWidgets('${view.slug} is labeled 48dp targets at $size', (
        tester,
      ) async {
        setViewport(tester, size);
        await tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
            home: Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: CalendarBarBottom(
                    view: view,
                    anchor: anchor,
                    days: [
                      for (var i = 0; i < 7; i++)
                        CalendarDates.addDays(anchor, i),
                    ],
                    onPrevious: () {},
                    onNext: () {},
                    onToday: () {},
                    onViewSelected: (_) {},
                    onTitleTap: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await expectTapTargetGuidelines(tester);
        expect(
          find.byKey(const ValueKey('calendar_jump_to_date')),
          view == CalendarView.upcoming ? findsNothing : findsOneWidget,
        );
      });
    }
  }

  // #4869: at a large text size a phone's row has no room for the arrows
  // beside the title and the menu, so they move into the menu.
  for (final scale in [1.0, 1.3, 2.0]) {
    testWidgets('a phone at ${scale}x text keeps the title in the row', (
      tester,
    ) async {
      setViewport(tester, narrowViewport);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final steps = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: Scaffold(
            appBar: QuarkAppBar(
              label: 'Calendar',
              icon: QuarkIcons.calendar_month_outlined,
              bottom: CalendarBarBottom(
                view: CalendarView.month,
                anchor: anchor,
                days: const [],
                onPrevious: () => steps.add('prev'),
                onNext: () => steps.add('next'),
                onToday: () {},
                onViewSelected: (_) {},
                onTitleTap: () {},
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final inMenu = scale > 1;
      expect(
        find.byKey(const ValueKey('calendar_prev')),
        inMenu ? findsNothing : findsOneWidget,
      );
      final title = tester.getSize(
        find.descendant(
          of: find.byKey(const ValueKey('calendar_jump_to_date')),
          matching: find.byType(Text),
        ),
      );
      expect(title.width, greaterThan(0));

      await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
      await tester.pumpAndSettle();
      for (final key in ['prev', 'next']) {
        final item = find.byKey(ValueKey('calendar_menu_$key'));
        expect(item, inMenu ? findsOneWidget : findsNothing);
      }
      if (inMenu) {
        await tester.tap(find.byKey(const ValueKey('calendar_menu_next')));
        await tester.pumpAndSettle();
        expect(steps, ['next']);
      }
    });
  }
}
