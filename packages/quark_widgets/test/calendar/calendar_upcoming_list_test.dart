import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// What is next, grouped by date, with due reminders and Show more (#4860).
final _today = DateTime(2026, 9, 29);
final _now = DateTime(2026, 9, 29, 15, 40);

final _vet = CalendarEventItem(
  eventId: 14,
  title: 'Vet',
  start: DateTime(2026, 9, 29, 16),
  end: DateTime(2026, 9, 29, 16, 45),
  reminderMinutes: 30,
);
final _teacher = CalendarEventItem(
  eventId: 15,
  title: 'Parent–teacher night',
  start: DateTime(2026, 9, 29, 19),
  end: DateTime(2026, 9, 29, 20, 30),
  location: 'Lincoln Elementary',
  reminderMinutes: 60,
);
final _water = CalendarEventItem(
  eventId: 5,
  title: 'Pay water bill',
  start: DateTime(2026, 9, 30),
  end: DateTime(2026, 10, 1),
  allDay: true,
);
final _soccer = CalendarEventItem(
  eventId: 7,
  title: 'Soccer practice',
  start: DateTime(2026, 10, 1, 17, 30),
  end: DateTime(2026, 10, 1, 19),
  repeat: CalendarRepeat.weekly,
);

final _days = [
  CalendarDayEvents(day: _today, events: [_vet, _teacher]),
  CalendarDayEvents(day: DateTime(2026, 9, 30), events: [_water]),
  CalendarDayEvents(day: DateTime(2026, 10, 1), events: [_soccer]),
  CalendarDayEvents(day: DateTime(2026, 10, 2), events: const []),
];

Widget _list({
  List<CalendarDayEvents>? days,
  bool isLoading = false,
  String? error,
  ValueChanged<CalendarEventItem>? onEventTap,
  VoidCallback? onAddEvent,
  VoidCallback? onRetry,
  bool hasMore = false,
  bool isLoadingMore = false,
  VoidCallback? onShowMore,
}) => CalendarUpcomingList(
  days: days ?? _days,
  today: _today,
  now: _now,
  isLoading: isLoading,
  error: error,
  onEventTap: onEventTap,
  onAddEvent: onAddEvent,
  onRetry: onRetry,
  hasMore: hasMore,
  isLoadingMore: isLoadingMore,
  onShowMore: onShowMore,
);

void main() {
  testBothViewports('groups the events under today, tomorrow and weekdays', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _list(), size: size);
    expect(find.textContaining('Today'), findsOneWidget);
    expect(find.textContaining('Tomorrow'), findsOneWidget);
    expect(find.textContaining('Thursday · October 1'), findsOneWidget);
    expect(find.textContaining('Friday'), findsNothing);
    expect(find.text('All day'), findsOneWidget);
    expect(find.textContaining('Every week on Thursday'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('a series with an end says until when', (
    tester,
    size,
  ) async {
    final ending = CalendarEventItem(
      eventId: 7,
      title: 'Soccer practice',
      start: DateTime(2026, 10, 1, 17, 30),
      end: DateTime(2026, 10, 1, 19),
      repeat: CalendarRepeat.weekly,
      repeatUntil: DateTime(2026, 11, 26),
    );
    await pumpAt(
      tester,
      _list(
        days: [
          CalendarDayEvents(day: DateTime(2026, 10, 1), events: [ending]),
        ],
      ),
      size: size,
    );
    expect(
      find.textContaining('Every week on Thursday until Nov 26, 2026'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows custom repeat rules in plain English (#4815)', (
    tester,
    size,
  ) async {
    final custom = CalendarEventItem(
      eventId: 40,
      title: 'PT session',
      start: DateTime(2026, 10, 1, 10),
      end: DateTime(2026, 10, 1, 11),
      repeat: CalendarRepeat.weekly,
      repeatInterval: 2,
      repeatWeekdays: const [DateTime.tuesday, DateTime.thursday],
      repeatUntil: DateTime(2026, 12, 31),
    );
    final birthday = CalendarEventItem(
      eventId: 41,
      title: 'Anniversary',
      start: DateTime(2026, 10, 2),
      end: DateTime(2026, 10, 3),
      allDay: true,
      repeat: CalendarRepeat.yearly,
    );
    await pumpAt(
      tester,
      _list(
        days: [
          CalendarDayEvents(day: DateTime(2026, 10, 1), events: [custom]),
          CalendarDayEvents(day: DateTime(2026, 10, 2), events: [birthday]),
        ],
      ),
      size: size,
    );
    expect(
      find.textContaining(
        'Every 2 weeks on Tuesday and Thursday until Dec 31, 2026',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Every year on October 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a due reminder says how soon the event starts', (tester) async {
    await pumpAt(tester, _list());
    expect(find.text('Starts in 20 min'), findsOneWidget);
  });

  test('a reminder is due from its time until its event is past', () {
    expect(
      CalendarReminders.isDue(_vet, DateTime(2026, 9, 29, 15, 29)),
      isFalse,
    );
    expect(
      CalendarReminders.isDue(_vet, DateTime(2026, 9, 29, 15, 30)),
      isTrue,
    );
    expect(CalendarReminders.isDue(_vet, DateTime(2026, 9, 29, 16)), isFalse);
    expect(CalendarReminders.isDue(_water, _now), isFalse);
    final onTheDay = CalendarEventItem(
      eventId: 9,
      title: 'Garden waste',
      start: _today,
      end: DateTime(2026, 9, 30),
      allDay: true,
      reminderMinutes: -540,
    );
    expect(
      CalendarReminders.isDue(onTheDay, DateTime(2026, 9, 29, 8, 59)),
      isFalse,
    );
    expect(CalendarReminders.isDue(onTheDay, DateTime(2026, 9, 29, 9)), isTrue);
    expect(CalendarReminders.isDue(onTheDay, DateTime(2026, 9, 30)), isFalse);
    expect(CalendarReminders.dueLabel(onTheDay, _now), 'Today');
  });

  testWidgets('taps through to the event', (tester) async {
    CalendarEventItem? tapped;
    await pumpAt(tester, _list(onEventTap: (e) => tapped = e));
    await tester.tap(
      find.byKey(const ValueKey('calendar_upcoming_7_2026-10-01')),
    );
    expect(tapped, _soccer);
  });

  testWidgets('shows a loader while nothing has loaded', (tester) async {
    await pumpAt(tester, _list(days: const [], isLoading: true));
    expect(find.byType(QuarkLoader), findsOneWidget);
  });

  // #2540: a failed load offers Try again, over events or in their place.
  for (final (name, days, vet) in [
    ('with events on show', _days, findsOneWidget),
    ('with nothing loaded', const <CalendarDayEvents>[], findsNothing),
  ]) {
    testBothViewports('a load error $name offers Try again', (
      tester,
      size,
    ) async {
      var retries = 0;
      await pumpAt(
        tester,
        _list(
          days: days,
          error: "Couldn't load your calendar.",
          onRetry: () => retries++,
        ),
        size: size,
      );
      expect(find.text("Couldn't load your calendar."), findsOneWidget);
      expect(find.text('Vet'), vet);
      await tester.tap(find.byKey(const ValueKey('calendar_upcoming_retry')));
      expect(retries, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('no Try again without an error or a handler', (tester) async {
    await pumpAt(tester, _list(onRetry: () {}));
    expect(find.byKey(const ValueKey('calendar_upcoming_retry')), findsNothing);
    await pumpAt(tester, _list(error: 'Failed.'));
    expect(find.byKey(const ValueKey('calendar_upcoming_retry')), findsNothing);
  });

  testWidgets('an empty year offers to add an event', (tester) async {
    var adds = 0;
    await pumpAt(
      tester,
      _list(
        days: [CalendarDayEvents(day: _today, events: const [])],
        onAddEvent: () => adds++,
      ),
    );
    expect(find.text('Nothing coming up'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('calendar_upcoming_add')));
    expect(adds, 1);
  });

  testBothViewports('a date past the coming week says how far off it is', (
    tester,
    size,
  ) async {
    final dentist = CalendarEventItem(
      eventId: 21,
      title: 'Dentist',
      start: DateTime(2026, 10, 20, 9),
      end: DateTime(2026, 10, 20, 10),
    );
    await pumpAt(
      tester,
      _list(
        days: [
          ..._days,
          CalendarDayEvents(day: DateTime(2026, 10, 20), events: [dentist]),
        ],
      ),
      size: size,
    );
    expect(find.textContaining('Tue, Oct 20'), findsOneWidget);
    expect(find.textContaining('in 3 weeks'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a daily series reads Every day', (tester) async {
    final walk = CalendarEventItem(
      eventId: 30,
      title: 'Walk the dog',
      start: DateTime(2026, 9, 30, 7),
      end: DateTime(2026, 9, 30, 7, 30),
      repeat: CalendarRepeat.daily,
    );
    await pumpAt(
      tester,
      _list(
        days: [
          CalendarDayEvents(day: DateTime(2026, 9, 30), events: [walk]),
        ],
      ),
    );
    expect(find.textContaining('Every day'), findsOneWidget);
    expect(find.textContaining('Daily'), findsNothing);
  });

  testBothViewports('Show more asks for the next page', (tester, size) async {
    var asks = 0;
    await pumpAt(
      tester,
      _list(hasMore: true, onShowMore: () => asks++),
      size: size,
    );
    final more = find.byKey(const ValueKey('calendar_upcoming_more'));
    await tester.scrollUntilVisible(more, 200);
    await tester.tap(more);
    expect(asks, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no Show more without more, and a loader while it loads', (
    tester,
  ) async {
    await pumpAt(tester, _list(onShowMore: () {}));
    expect(find.byKey(const ValueKey('calendar_upcoming_more')), findsNothing);

    await pumpAt(
      tester,
      _list(hasMore: true, isLoadingMore: true, onShowMore: () {}),
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('calendar_upcoming_more')),
        matching: find.byType(QuarkLoader),
      ),
      findsOneWidget,
    );
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(
      tester,
      _list(onEventTap: (_) {}, onAddEvent: () {}),
      size: size,
    );

    await expectTapTargetGuidelines(tester);
  });

  testTextScales('holds together', (tester, size) async {
    final long = CalendarEventItem(
      eventId: 9,
      title:
          'Parent–teacher conference with Ms. Abernathy-Richardson about the field trip',
      start: DateTime(2026, 9, 29, 15, 50),
      end: DateTime(2026, 9, 29, 17),
      location: 'Lincoln Elementary School, room 214',
      reminderMinutes: 15,
    );
    await pumpAt(
      tester,
      _list(
        days: [
          CalendarDayEvents(day: _today, events: [long, _vet, _teacher]),
          ..._days.skip(1),
        ],
        onEventTap: (_) {},
      ),
      size: size,
    );
    final title = tester.renderObject<RenderParagraph>(find.text(long.title));
    expect(title.maxLines, 1);
    await expectHoldsTogether(tester, size);
  });

  testTextScales('its empty state holds together', (tester, size) async {
    await pumpAt(
      tester,
      _list(days: const [], onAddEvent: () {}),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });

  // #4835: whose each event is.
  testBothViewports('a row shows whose the event is', (tester, size) async {
    final days = [
      CalendarDayEvents(
        day: _today,
        events: [
          CalendarEventItem(
            eventId: _teacher.eventId,
            title: _teacher.title,
            start: _teacher.start,
            end: _teacher.end,
            location: _teacher.location,
            people: const ['ada', 'sam'],
          ),
        ],
      ),
    ];
    await pumpAt(tester, _list(days: days), size: size);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('avatar_ada')), findsOneWidget);
    expect(find.byKey(const ValueKey('avatar_sam')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
