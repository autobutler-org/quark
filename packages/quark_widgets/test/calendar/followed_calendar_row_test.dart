import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// One followed calendar in the Sync dialog (#4885).
void main() {
  final now = DateTime(2026, 10, 8, 15); // a Thursday

  Widget row(FollowedCalendarItem calendar, {List<String>? events}) =>
      FollowedCalendarRow(
        calendar: calendar,
        now: now,
        onVisibleChanged: (visible) => events?.add('visible $visible'),
        onRename: () => events?.add('rename'),
        onChangeColor: () => events?.add('color'),
        onStopFollowing: () => events?.add('remove'),
      );

  testBothViewports('shows its name and when it was last updated', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      row(
        FollowedCalendarItem(
          id: 3,
          name: 'School terms with a name long enough to need trimming',
          lastUpdated: now.subtract(const Duration(hours: 2)),
        ),
      ),
      size: size,
    );
    expect(find.textContaining('School terms'), findsOneWidget);
    expect(find.text('Updated 2 hours ago'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('says since when a failing calendar is unreachable', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      row(
        FollowedCalendarItem(
          id: 3,
          name: 'Swim club',
          failing: true,
          lastUpdated: DateTime(2026, 10, 6, 9),
        ),
      ),
      size: size,
    );
    final status = tester.widget<Text>(
      find.text("Couldn't be reached since Tuesday"),
    );
    final element = tester.element(find.byType(FollowedCalendarRow));
    expect(status.style?.color, QuarkTokens.of(element).warning);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the switch shows or hides it', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      row(
        const FollowedCalendarItem(id: 3, name: 'School terms'),
        events: events,
      ),
    );
    expect(find.text('Not updated yet'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('followed_calendar_visible_3')));
    expect(events, ['visible false']);
  });

  testWidgets('its menu renames, recolors and stops following', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      row(
        const FollowedCalendarItem(id: 3, name: 'School terms'),
        events: events,
      ),
    );
    for (final key in const [
      'followed_calendar_rename_3',
      'followed_calendar_color_3',
      'followed_calendar_remove_3',
    ]) {
      await tester.tap(find.byKey(const ValueKey('followed_calendar_menu_3')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
    }
    expect(events, ['rename', 'color', 'remove']);
  });
}
