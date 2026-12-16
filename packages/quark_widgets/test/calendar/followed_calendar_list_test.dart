import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The calendars the household follows (#4885).
void main() {
  final now = DateTime(2026, 10, 8, 15);
  const calendars = [
    FollowedCalendarItem(id: 1, name: 'School terms'),
    FollowedCalendarItem(id: 2, name: 'Swim club', visible: false),
  ];

  Widget list({
    List<FollowedCalendarItem> calendars = calendars,
    bool isLoading = false,
    String? error,
    List<String>? events,
  }) => FollowedCalendarList(
    calendars: calendars,
    now: now,
    isLoading: isLoading,
    error: error,
    onVisibleChanged: (id, visible) => events?.add('visible $id $visible'),
    onRename: (id) => events?.add('rename $id'),
    onChangeColor: (id) => events?.add('color $id'),
    onStopFollowing: (id) => events?.add('remove $id'),
  );

  testBothViewports('lists a row per calendar', (tester, size) async {
    await pumpAt(tester, list(), size: size);
    expect(find.byType(FollowedCalendarRow), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testBothViewports('says when there are none', (tester, size) async {
    await pumpAt(tester, list(calendars: const []), size: size);
    expect(
      find.byKey(const ValueKey('followed_calendars_empty')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('loads with a loader, and keeps rows on a reload', (
    tester,
  ) async {
    await pumpAt(tester, list(calendars: const [], isLoading: true));
    expect(
      find.byKey(const ValueKey('followed_calendars_loading')),
      findsOneWidget,
    );
    await pumpAt(tester, list(isLoading: true));
    expect(
      find.byKey(const ValueKey('followed_calendars_loading')),
      findsNothing,
    );
    expect(find.byType(FollowedCalendarRow), findsNWidgets(2));
  });

  testWidgets('shows the error it is given', (tester) async {
    await pumpAt(
      tester,
      list(calendars: const [], error: "Couldn't load the calendars."),
    );
    expect(find.text("Couldn't load the calendars."), findsOneWidget);
  });

  testWidgets('names the calendar in every callback', (tester) async {
    final events = <String>[];
    await pumpAt(tester, list(events: events));
    await tester.tap(find.byKey(const ValueKey('followed_calendar_visible_2')));
    await tester.tap(find.byKey(const ValueKey('followed_calendar_menu_1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('followed_calendar_remove_1')));
    await tester.pumpAndSettle();
    expect(events, ['visible 2 true', 'remove 1']);
  });
}
