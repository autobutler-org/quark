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
}) => CalendarAgendaList(
  days: days ?? _week(),
  today: _today,
  isLoading: isLoading,
  onEventTap: onEventTap,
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
      // One line, and the whole title on it.
      expect(paragraph.maxLines, 1, reason: title);
      expect(paragraph.didExceedMaxLines, isFalse, reason: title);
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
              events: const [],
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
}
