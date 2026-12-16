import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The Month view (#4862): the grid alone on a wide screen, and on a phone
/// the selected date's events listed under a compact grid.
final _today = DateTime(2026, 8, 4);

CalendarEventItem _timed(int id, String title, int day, int hour) =>
    CalendarEventItem(
      eventId: id,
      title: title,
      start: DateTime(2026, 8, day, hour),
      end: DateTime(2026, 8, day, hour + 1),
      location: id.isEven ? 'Community center' : '',
    );

// August 2026 starts on a Saturday, so a Sunday-first grid has six weeks.
final _events = [
  for (var i = 0; i < 5; i++) _timed(10 + i, 'Thing $i', 4, 8 + i),
  _timed(20, 'Dentist', 12, 15),
];

Widget _view({
  DateTime? selectedDay,
  bool isLoading = false,
  ValueChanged<DateTime>? onDaySelected,
  ValueChanged<DateTime>? onDayOpen,
  ValueChanged<DateTime>? onDayLongPress,
  ValueChanged<CalendarEventItem>? onEventTap,
  ValueChanged<DateTime>? onAddOn,
}) => CalendarMonthView(
  selectedDay: selectedDay ?? _today,
  today: _today,
  events: _events,
  firstWeekday: DateTime.sunday,
  isLoading: isLoading,
  onDaySelected: onDaySelected,
  onDayOpen: onDayOpen,
  onDayLongPress: onDayLongPress,
  onEventTap: onEventTap,
  onAddOn: onAddOn,
);

const _heading = ValueKey('calendar_month_day_heading');

ValueKey<String> _row(CalendarEventItem item) =>
    ValueKey('calendar_month_day_event_${item.key}');

void main() {
  testBothViewports('a phone lists the selected date under the month', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _view(), size: size);
    expect(find.byKey(const ValueKey('calendar_day_2026-08-04')), findsOne);
    if (size == narrowViewport) {
      expect(find.byKey(_heading), findsOneWidget);
      expect(find.text('Today · Tue Aug 4'), findsOneWidget);
      expect(find.byKey(_row(_events.first)), findsOneWidget);
      expect(find.byKey(const ValueKey('calendar_dots_2026-08-04')), findsOne);
    } else {
      expect(find.byKey(_heading), findsNothing);
      expect(find.byKey(_row(_events.first)), findsNothing);
    }
    expect(tester.takeException(), isNull);
  });

  testLargeText('lays out without overflow', (tester, size) async {
    await pumpAt(tester, _view(), size: size);
    expect(tester.takeException(), isNull);
    await pumpAt(tester, _view(selectedDay: DateTime(2026, 8, 5)), size: size);
    expect(tester.takeException(), isNull);
  });

  testWidgets('three rows show under a six-week month on a small phone', (
    tester,
  ) async {
    // The height a 360x640 phone leaves the Calendar page's body, under its
    // bar and the bar's view row; `calendar_page_test` measures the same.
    const body = 532.0;
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.topCenter,
        child: SizedBox(height: body, child: _view()),
      ),
      size: narrowViewport,
    );
    expect(
      find.byKey(const ValueKey('calendar_day_2026-09-05')),
      findsOneWidget,
    );
    for (final item in _events.take(3)) {
      final row = find.byKey(_row(item));
      expect(row, findsOneWidget, reason: item.title);
      expect(tester.getRect(row).bottom, lessThanOrEqualTo(body));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a phone selects a date, and opens the selected one', (
    tester,
  ) async {
    final selected = <DateTime>[];
    final opened = <DateTime>[];
    await pumpAt(
      tester,
      _view(onDaySelected: selected.add, onDayOpen: opened.add),
      size: narrowViewport,
    );

    await tester.tap(find.byKey(const ValueKey('calendar_day_2026-08-12')));
    expect(selected, [DateTime(2026, 8, 12)]);
    expect(opened, isEmpty);

    await tester.tap(find.byKey(const ValueKey('calendar_day_2026-08-04')));
    await tester.tap(find.byKey(_heading));
    expect(opened, [DateTime(2026, 8, 4), DateTime(2026, 8, 4)]);
    expect(selected, hasLength(1));
  });

  testWidgets('a phone opens a listed event and long-presses a date', (
    tester,
  ) async {
    CalendarEventItem? tapped;
    DateTime? pressed;
    await pumpAt(
      tester,
      _view(
        onEventTap: (item) => tapped = item,
        onDayLongPress: (d) {
          pressed = d;
        },
      ),
      size: narrowViewport,
    );
    await tester.tap(find.byKey(_row(_events[1])));
    expect(tapped, _events[1]);
    await tester.longPress(
      find.byKey(const ValueKey('calendar_day_2026-08-20')),
    );
    expect(pressed, DateTime(2026, 8, 20));
  });

  testWidgets('an empty date offers to add an event on it', (tester) async {
    DateTime? added;
    await pumpAt(
      tester,
      _view(selectedDay: DateTime(2026, 8, 5), onAddOn: (d) => added = d),
      size: narrowViewport,
    );
    expect(find.text('Nothing on this day'), findsOneWidget);
    expect(find.text('Nothing planned this month'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('calendar_month_day_add')));
    expect(added, DateTime(2026, 8, 5));
  });

  testWidgets('an empty date says nothing while loading', (tester) async {
    await pumpAt(
      tester,
      _view(selectedDay: DateTime(2026, 8, 5), isLoading: true),
      size: narrowViewport,
    );
    expect(find.text('Nothing on this day'), findsNothing);
    expect(find.byKey(_heading), findsOneWidget);
  });

  testWidgets('a wide month opens a tapped date', (tester) async {
    final opened = <DateTime>[];
    final selected = <DateTime>[];
    await pumpAt(
      tester,
      _view(onDaySelected: selected.add, onDayOpen: opened.add),
    );
    await tester.tap(find.byKey(const ValueKey('calendar_day_2026-08-12')));
    expect(opened, [DateTime(2026, 8, 12)]);
    expect(selected, isEmpty);
  });
}
