import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The List view (#4231): a week by day under a strip of its dates.
final _today = DateTime(2026, 11, 17);

final _dentist = CalendarEventItem(
  eventId: 1,
  title: 'Dentist',
  start: DateTime(2026, 11, 17, 9),
  end: DateTime(2026, 11, 17, 10),
  location: 'Main St Dental',
);
final _soccer = CalendarEventItem(
  eventId: 2,
  title: 'Soccer practice',
  start: DateTime(2026, 11, 17, 17, 30),
  end: DateTime(2026, 11, 17, 19),
  colorIndex: 2,
);
final _bins = CalendarEventItem(
  eventId: 3,
  title: 'Bins out',
  start: DateTime(2026, 11, 21),
  end: DateTime(2026, 11, 22),
  allDay: true,
);

/// Sunday Nov 15 to Saturday Nov 21.
List<CalendarDayEvents> _week({bool empty = false}) => [
  for (var i = 0; i < 7; i++)
    CalendarDayEvents(
      day: DateTime(2026, 11, 15 + i),
      events: empty
          ? const []
          : [
              for (final item in [_dentist, _soccer, _bins])
                if (item.dates.any(
                  (d) => CalendarDates.isSameDay(d, DateTime(2026, 11, 15 + i)),
                ))
                  item,
            ],
    ),
];

Widget _list({
  List<CalendarDayEvents>? days,
  bool isLoading = false,
  ValueChanged<CalendarEventItem>? onEventTap,
  CalendarEventItem? nextEvent,
  ValueChanged<CalendarEventItem>? onNextEventTap,
}) => CalendarAgendaList(
  days: days ?? _week(),
  today: _today,
  isLoading: isLoading,
  onEventTap: onEventTap,
  nextEvent: nextEvent,
  onNextEventTap: onNextEventTap,
);

void main() {
  testBothViewports('shows the strip, the headings and the events', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _list(), size: size);
    await tester.pumpAndSettle();

    for (var d = 15; d <= 21; d++) {
      expect(find.byKey(ValueKey('calendar_strip_2026-11-$d')), findsOneWidget);
    }
    expect(find.text('Today · Tue Nov 17'), findsOneWidget);
    expect(find.text('Tomorrow · Wed Nov 18'), findsOneWidget);
    expect(find.text('Main St Dental'), findsOneWidget);
    expect(find.text('All day'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('an event title is never wrapped mid-word', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _list(), size: size);
    await tester.pumpAndSettle();

    for (final title in ['Dentist', 'Soccer practice']) {
      final paragraph = tester.renderObject<RenderParagraph>(find.text(title));
      // One line, and the whole title on it where it fits. The test font
      // draws every glyph a square em, so its times take a phone row's
      // room and "Soccer practice" ends in an ellipsis there instead.
      expect(paragraph.maxLines, 1, reason: title);
      if (title == 'Dentist' || size == wideViewport) {
        expect(paragraph.didExceedMaxLines, isFalse, reason: title);
      }
      expect(
        paragraph.size.height,
        lessThan(paragraph.text.style!.fontSize! * 2),
        reason: title,
      );
    }
    expect(tester.takeException(), isNull);
  });

  testBothViewports('an empty date says so', (tester, size) async {
    await pumpAt(tester, _list(), size: size);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('calendar_agenda_empty_2026-11-18')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('calendar_agenda_empty_2026-11-17')),
      findsNothing,
    );
  });

  testWidgets('while loading, an empty date says nothing', (tester) async {
    await pumpAt(tester, _list(days: _week(empty: true), isLoading: true));
    expect(find.text('No events'), findsNothing);
    expect(find.text('Nothing this week'), findsNothing);
  });

  // #4860: an empty week says so once, and links to the next event.
  testBothViewports('an empty week names the next event and goes to it', (
    tester,
    size,
  ) async {
    final later = CalendarEventItem(
      eventId: 9,
      title: 'Dentist',
      start: DateTime(2027, 1, 12, 9),
      end: DateTime(2027, 1, 12, 10),
    );
    final tapped = <CalendarEventItem>[];
    await pumpAt(
      tester,
      _list(
        days: _week(empty: true),
        nextEvent: later,
        onNextEventTap: tapped.add,
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    expect(find.text('Nothing this week'), findsOneWidget);
    expect(find.text('No events'), findsNothing);
    expect(find.text('Next: Dentist, Tue Jan 12'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('calendar_agenda_next')));
    expect(tapped, [later]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an empty week with nothing later has no link', (tester) async {
    await pumpAt(
      tester,
      _list(days: _week(empty: true), onNextEventTap: (_) {}),
    );
    await tester.pumpAndSettle();
    expect(find.text('Nothing this week'), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar_agenda_next')), findsNothing);
  });

  testWidgets('it opens on today', (tester) async {
    await pumpAt(tester, _list(), size: const Size(360, 420));
    await tester.pumpAndSettle();

    final strip = tester.getBottomLeft(
      find.byKey(const ValueKey('calendar_strip_2026-11-17')),
    );
    final heading = tester.getTopLeft(
      find.byKey(const ValueKey('calendar_agenda_day_2026-11-17')),
    );
    // Today's heading sits right under the strip, Sunday and Monday above.
    expect(heading.dy - strip.dy, lessThan(16));
  });

  testWidgets('tapping a date scrolls the list to it', (tester) async {
    await pumpAt(tester, _list(), size: const Size(360, 420));
    await tester.pumpAndSettle();
    final saturday = find.byKey(
      const ValueKey('calendar_agenda_day_2026-11-21'),
    );
    final below = tester.getTopLeft(saturday).dy;

    await tester.tap(find.byKey(const ValueKey('calendar_strip_2026-11-21')));
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(saturday).dy, lessThan(below));
    expect(find.text('Bins out').hitTestable(), findsOneWidget);
  });

  testWidgets('tapping a date under reduced motion jumps', (tester) async {
    reduceMotion(tester);
    await pumpAt(tester, _list(), size: const Size(360, 420));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calendar_strip_2026-11-21')));
    await tester.pump();
    expect(find.text('Bins out').hitTestable(), findsOneWidget);
  });

  testWidgets('tapping an event reports it', (tester) async {
    CalendarEventItem? tapped;
    await pumpAt(tester, _list(onEventTap: (item) => tapped = item));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('calendar_agenda_${_soccer.key}')));
    expect(tapped, _soccer);
  });

  testWidgets('a week without today opens at its first date', (tester) async {
    await pumpAt(tester, _list(), size: const Size(360, 420));
    await tester.pumpAndSettle();
    await pumpAt(
      tester,
      _list(
        days: [
          for (var i = 0; i < 7; i++)
            CalendarDayEvents(
              day: DateTime(2026, 11, 22 + i),
              events: [
                if (i == 6)
                  CalendarEventItem(
                    eventId: 4,
                    title: 'Bake sale',
                    start: DateTime(2026, 11, 28, 10),
                    end: DateTime(2026, 11, 28, 12),
                  ),
              ],
            ),
        ],
      ),
      size: const Size(360, 420),
    );
    await tester.pumpAndSettle();
    expect(
      find
          .byKey(const ValueKey('calendar_agenda_day_2026-11-22'))
          .hitTestable(),
      findsOneWidget,
    );
  });

  testTextScales('holds together', (tester, size) async {
    final long = CalendarEventItem(
      eventId: 9,
      title:
          'Parent–teacher conference with Ms. Abernathy-Richardson about the field trip',
      start: DateTime(2026, 11, 17, 12, 30),
      end: DateTime(2026, 11, 17, 13, 45),
      location: 'Lincoln Elementary School, room 214',
    );
    final days = [
      for (final day in _week())
        CalendarDayEvents(
          day: day.day,
          events: [
            ...day.events,
            if (CalendarDates.isSameDay(day.day, _today)) long,
          ],
        ),
    ];
    await pumpAt(
      tester,
      _list(days: days, onEventTap: (_) {}),
      size: size,
    );
    await tester.pumpAndSettle();

    // The long title ends in an ellipsis on its one line.
    final title = tester.renderObject<RenderParagraph>(find.text(long.title));
    expect(title.maxLines, 1);
    expect(
      title.size.height,
      lessThan(title.text.style!.fontSize! * largeTextScale * 2),
    );
    // Its times show whole, not cut off at the side.
    for (final time in ['12:30 PM', '1:45 PM']) {
      final paragraph = tester.renderObject<RenderParagraph>(find.text(time));
      expect(paragraph.didExceedMaxLines, isFalse, reason: time);
      expect(
        paragraph.size.width,
        greaterThanOrEqualTo(
          paragraph.getMaxIntrinsicWidth(double.infinity) - 0.5,
        ),
        reason: time,
      );
    }
    await expectHoldsTogether(tester, size);
  });

  // #4835: whose each event is, and none for everyone.
  testBothViewports('a row shows whose the event is', (tester, size) async {
    final shared = CalendarEventItem(
      eventId: 4,
      title: 'Family dinner',
      start: DateTime(2026, 11, 17, 18),
      end: DateTime(2026, 11, 17, 19),
      household: true,
    );
    final days = [
      CalendarDayEvents(
        day: _today,
        events: [
          CalendarEventItem(
            eventId: _dentist.eventId,
            title: _dentist.title,
            start: _dentist.start,
            end: _dentist.end,
            people: const ['ada', 'sam', 'lee', 'jo', 'max'],
          ),
          shared,
        ],
      ),
    ];
    final semantics = tester.ensureSemantics();
    await pumpAt(tester, _list(days: days), size: size);
    await tester.pumpAndSettle();
    expect(find.byType(CalendarEventPeople), findsOneWidget);
    expect(find.text('+2'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('Family dinner.*For everyone')),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(RegExp('Dentist.*For ada, sam, lee, jo and max')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  // #4815: List rows use the same plain-English repeat words as Upcoming and
  // the event form.
  testBothViewports('a repeating row shows its plain-English repeat rule', (
    tester,
    size,
  ) async {
    final repeating = CalendarEventItem(
      eventId: 20,
      title: 'Board meeting',
      start: DateTime(2026, 11, 17, 10),
      end: DateTime(2026, 11, 17, 11),
      location: 'Library',
      repeat: CalendarRepeat.monthly,
      repeatMonthlyBy: CalendarMonthlyBy.weekday,
      repeatUntil: DateTime(2027, 6, 1),
    );
    final days = [
      CalendarDayEvents(day: _today, events: [repeating]),
    ];
    final semantics = tester.ensureSemantics();
    await pumpAt(tester, _list(days: days), size: size);
    await tester.pumpAndSettle();
    expect(
      find.text('Library · Every month on the third Tuesday until Jun 1, 2027'),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(
        RegExp(
          'Board meeting.*Every month on the third Tuesday until Jun 1, 2027',
        ),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });
}
