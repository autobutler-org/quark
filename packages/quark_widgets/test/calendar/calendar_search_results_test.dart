import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Calendar search results grouped into Coming up and Earlier (#4825).
final _eyeAppointment = CalendarEventItem(
  eventId: 11,
  title: 'Eye appointment',
  start: DateTime(2026, 10, 4, 14, 30),
  end: DateTime(2026, 10, 4, 15, 15),
  location: 'Downtown Clinic',
  colorIndex: 2,
);

final _birthday = CalendarEventItem(
  eventId: 12,
  title: 'Eye doctor follow-up',
  start: DateTime(2026, 10, 12),
  end: DateTime(2026, 10, 13),
  allDay: true,
  colorIndex: 1,
);

final _boiler = CalendarEventItem(
  eventId: 21,
  title: 'Boiler service',
  start: DateTime(2026, 8, 15, 9),
  end: DateTime(2026, 8, 15, 10, 30),
  location: 'Basement',
  colorIndex: 0,
);

void main() {
  testBothViewports(
    'groups Coming up and Earlier with title, date in words, time and place',
    (tester, size) async {
      await pumpAt(
        tester,
        CalendarSearchResults(
          comingUp: [_eyeAppointment, _birthday],
          earlier: [_boiler],
          hasSearched: true,
        ),
        size: size,
      );

      expect(find.text('Coming up'), findsOneWidget);
      expect(find.text('Earlier'), findsOneWidget);
      expect(find.text('Eye appointment'), findsOneWidget);
      expect(find.text('Downtown Clinic'), findsOneWidget);
      expect(find.textContaining('Sun, Oct 4, 2026'), findsOneWidget);
      expect(find.textContaining('2:30 – 3:15 PM'), findsOneWidget);
      expect(find.text('Eye doctor follow-up'), findsOneWidget);
      expect(find.textContaining('All day'), findsOneWidget);
      expect(find.text('Boiler service'), findsOneWidget);
      expect(find.text('Basement'), findsOneWidget);
      expect(find.textContaining('Sat, Aug 15, 2026'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports('shows QuarkLoader while searching', (tester, size) async {
    await pumpAt(
      tester,
      const CalendarSearchResults(comingUp: [], earlier: [], isLoading: true),
      size: size,
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text('No events match'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows "No events match" when search finds nothing', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const CalendarSearchResults(comingUp: [], earlier: [], hasSearched: true),
      size: size,
    );

    expect(find.text('No events match'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows prompt before a search has run', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const CalendarSearchResults(
        comingUp: [],
        earlier: [],
        hasSearched: false,
      ),
      size: size,
    );

    expect(find.text('Search the calendar'), findsOneWidget);
    expect(find.text('No events match'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows error and calls onRetry when Try again is tapped', (
    tester,
  ) async {
    var retried = false;
    await pumpAt(
      tester,
      CalendarSearchResults(
        comingUp: const [],
        earlier: const [],
        error: "Couldn't search the calendar.",
        onRetry: () => retried = true,
      ),
    );

    expect(find.text("Couldn't search the calendar."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('calendar_search_retry')));
    expect(retried, isTrue);
  });

  testWidgets('tapping a result calls onEventTap with that occurrence', (
    tester,
  ) async {
    CalendarEventItem? tapped;
    await pumpAt(
      tester,
      CalendarSearchResults(
        comingUp: [_eyeAppointment],
        earlier: [_boiler],
        hasSearched: true,
        onEventTap: (item) => tapped = item,
      ),
    );

    await tester.tap(
      find.byKey(ValueKey('calendar_search_result_${_boiler.key}')),
    );
    expect(tapped, _boiler);
  });
}
