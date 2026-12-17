import 'dart:ui' show SemanticsAction, SemanticsHitTestBehavior;

import 'package:flutter/gestures.dart'
    show
        PointerDeviceKind,
        PointerHoverEvent,
        PointerScrollEvent,
        kLongPressTimeout;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/calendar/calendar_time_grid/time_grid_event_mover.dart';
import 'package:quark_widgets/src/calendar/calendar_time_grid/time_grid_hour_gutter.dart';
import 'package:quark_widgets/src/calendar/calendar_time_grid/time_grid_layout.dart';

import '../support/pump.dart';

/// The hourly timeline behind the Day and Week views.
final _today = DateTime(2026, 9, 29);
final _now = DateTime(2026, 9, 29, 15, 40);

CalendarEventItem _at(int id, String title, int hour, int minute, int length) {
  final start = DateTime(2026, 9, 29, hour, minute);
  return CalendarEventItem(
    eventId: id,
    title: title,
    start: start,
    end: start.add(Duration(minutes: length)),
  );
}

final _call = _at(1, 'Insurance call', 12, 0, 45);
final _lunch = _at(2, 'Lunch with Sam', 12, 30, 60);
final _vet = _at(3, 'Vet', 16, 0, 45);
final _garden = CalendarEventItem(
  eventId: 4,
  title: 'Garden waste pickup',
  start: _today,
  end: DateTime(2026, 9, 30),
  allDay: true,
);
final _blip = _at(8, 'Blip', 14, 0, 5);

/// Two more all-day events on [_today], enough with [_garden] to overflow
/// its cell into a "+N" line.
final _moreAllDay = [
  for (final (id, title) in [(9, 'Rent due'), (10, 'Bins out')])
    CalendarEventItem(
      eventId: id,
      title: title,
      start: _today,
      end: DateTime(2026, 9, 30),
      allDay: true,
    ),
];

Widget _grid({
  required List<DateTime> days,
  List<CalendarEventItem>? events,
  DateTime? now,
  ValueChanged<DateTime>? onSlotTap,
  ValueChanged<CalendarEventItem>? onEventTap,
  void Function(CalendarEventItem item, DateTime start, DateTime end)?
  onEventReschedule,
  ValueChanged<DateTime>? onDayTap,
  VoidCallback? onAddEvent,
  bool isLoading = false,
}) => CalendarTimeGrid(
  days: days,
  today: _today,
  now: now,
  initialHour: 11,
  events: events ?? [_call, _lunch, _vet, _garden],
  onSlotTap: onSlotTap,
  onEventTap: onEventTap,
  onEventReschedule: onEventReschedule,
  onDayTap: onDayTap,
  onAddEvent: onAddEvent,
  isLoading: isLoading,
);

void main() {
  group('layoutDay', () {
    test('splits overlapping events into lanes', () {
      final placed = {
        for (final p in layoutDay(_today, [_vet, _lunch, _call])) p.item: p,
      };
      expect(placed[_call]!.lanes, 2);
      expect(placed[_lunch]!.lanes, 2);
      expect({placed[_call]!.lane, placed[_lunch]!.lane}, {0, 1});
      expect(placed[_vet]!.lanes, 1);
      expect(placed[_vet]!.startMinute, 16 * 60);
      expect(placed[_vet]!.endMinute, 16 * 60 + 45);
      expect(placed[_call]!.group, placed[_lunch]!.group);
      expect(placed[_vet]!.group, isNot(placed[_call]!.group));
    });

    test('clips an event across midnight to each day', () {
      final late = CalendarEventItem(
        eventId: 5,
        title: 'Late show',
        start: DateTime(2026, 9, 29, 23),
        end: DateTime(2026, 9, 30, 1),
      );
      final first = layoutDay(_today, [late]).single;
      expect((first.startMinute, first.endMinute), (23 * 60, 24 * 60));
      final second = layoutDay(DateTime(2026, 9, 30), [late]).single;
      expect((second.startMinute, second.endMinute), (0, 60));
    });

    test('draws a very short event tall enough to tap', () {
      final blip = _at(6, 'Blip', 9, 0, 5);
      final placed = layoutDay(_today, [blip]).single;
      expect(placed.endMinute - placed.startMinute, minimumBlockMinutes);
    });

    test('draws nothing shorter than the minimum it is asked for', () {
      final placed = layoutDay(_today, [_blip, _vet], minimumMinutes: 48);
      expect([
        for (final p in placed) p.endMinute - p.startMinute,
      ], everyElement(greaterThanOrEqualTo(48)));
      expect(placed.first.startMinute, 14 * 60);
    });

    test('backs a short event up from midnight to keep its height', () {
      final nightcap = _at(11, 'Nightcap', 23, 50, 10);
      final placed = layoutDay(_today, [nightcap], minimumMinutes: 48).single;
      expect((placed.startMinute, placed.endMinute), (24 * 60 - 48, 24 * 60));
    });

    test('skips all-day events and other dates', () {
      final tomorrow = CalendarEventItem(
        eventId: 7,
        title: 'Tomorrow',
        start: DateTime(2026, 9, 30, 9),
        end: DateTime(2026, 9, 30, 10),
      );
      expect(layoutDay(_today, [_garden, tomorrow]), isEmpty);
    });
  });

  testBothViewports('a day shows its events and its all-day row', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      _grid(days: [_today], now: _now),
      size: size,
    );
    expect(find.text('Garden waste pickup'), findsOneWidget);
    expect(find.text('Insurance call'), findsOneWidget);
    expect(find.text('Lunch with Sam'), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar_now_line')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('calendar_day_header_2026-09-29')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('a week heads each column and taps through to a day', (
    tester,
    size,
  ) async {
    DateTime? opened;
    await pumpAt(
      tester,
      _grid(days: CalendarDates.weekOf(_today), onDayTap: (d) => opened = d),
      size: size,
    );
    for (final day in CalendarDates.weekOf(_today)) {
      expect(
        find.byKey(ValueKey('calendar_day_header_${CalendarDates.key(day)}')),
        findsOneWidget,
      );
    }
    expect(find.text('No all-day events'), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('calendar_day_header_2026-10-01')),
    );
    expect(opened, DateTime(2026, 10, 1));
    expect(tester.takeException(), isNull);
  });

  // #3251: the web semantics tree is on for every user, and a node with a tap
  // action is a click target. A flick that finishes on that target arrives as
  // a tap. The node stays a button a screen reader can press, and stays
  // transparent so the pointer reaches the drag that pages the day.
  testBothViewports(
    'an empty hour and an event let a drag through and still take a tap',
    (tester, size) async {
      final taps = <String>[];
      await pumpAt(
        tester,
        _grid(
          days: [_today],
          events: [_vet],
          onSlotTap: (_) => taps.add('slot'),
          onEventTap: (_) => taps.add('event'),
          onEventReschedule: (_, _, _) {},
        ),
        size: size,
      );
      final handle = tester.ensureSemantics();
      final slot = find.byKey(const ValueKey('calendar_slot_2026-09-29_13'));
      final event = find.byKey(const ValueKey('calendar_event_3_2026-09-29'));

      for (final target in [slot, event]) {
        final node = tester.getSemantics(target);
        final data = node.getSemanticsData();
        expect(node.hitTestBehavior, SemanticsHitTestBehavior.transparent);
        expect(data.flagsCollection.isButton, isTrue);
        expect(data.hasAction(SemanticsAction.tap), isTrue);
      }
      // The mover's keys stay on the event, not a second node that would
      // put the tap action back on a target the pointer can hit.
      expect(
        tester.getSemantics(event).getSemanticsData().hint,
        contains('Alt'),
      );

      Future<void> flick(Finder target) async {
        final gesture = await tester.startGesture(tester.getCenter(target));
        await gesture.moveBy(
          const Offset(-90, 0),
          timeStamp: const Duration(milliseconds: 16),
        );
        await gesture.up(timeStamp: const Duration(milliseconds: 32));
        await tester.pump();
      }

      await flick(slot);
      await flick(event);
      expect(taps, isEmpty);

      tester
          .getSemantics(slot)
          .owner!
          .performAction(tester.getSemantics(slot).id, SemanticsAction.tap);
      await tester.pump();
      await tester.tap(event);
      await tester.pump();
      expect(taps, ['slot', 'event']);
      handle.dispose();
    },
  );

  testWidgets('the now line only shows on its own date', (tester) async {
    await pumpAt(
      tester,
      _grid(days: [DateTime(2026, 9, 30)], now: _now),
      size: wideViewport,
    );
    expect(find.byKey(const ValueKey('calendar_now_line')), findsNothing);
  });

  testWidgets('a phone week keeps event titles and drops their times', (
    tester,
  ) async {
    await pumpAt(
      tester,
      _grid(days: CalendarDates.weekOf(_today)),
      size: narrowViewport,
    );
    expect(find.text('Lunch with Sam'), findsOneWidget);
    expect(find.text('12:30 – 1:30 PM'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  group('touch targets (#2939)', () {
    final week = CalendarDates.weekOf(_today);
    final crowd = find.byKey(const ValueKey('calendar_crowd_2026-09-29_720'));
    final lunch = find.byKey(const ValueKey('calendar_event_2_2026-09-29'));
    final blip = find.byKey(const ValueKey('calendar_event_8_2026-09-29'));

    for (final (name, days) in [
      ('week', week),
      ('day', [_today]),
    ]) {
      testBothViewports("a $name's slots, events, all-day lines and dates "
          'are labeled 48dp targets a screen reader can press', (
        tester,
        size,
      ) async {
        await pumpAt(
          tester,
          _grid(
            days: days,
            events: [_call, _lunch, _vet, _blip, _garden, ..._moreAllDay],
            onSlotTap: (_) {},
            onEventTap: (_) {},
            onDayTap: (_) {},
          ),
          size: size,
        );

        expect(
          find.byKey(const ValueKey('calendar_all_day_more_2026-09-29')),
          findsOneWidget,
        );
        await expectTapTargetGuidelines(tester);
      });
    }

    testBothViewports('a five-minute event is drawn a target tall', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        _grid(days: [_today], events: [_blip], onEventTap: (_) {}),
        size: size,
      );
      expect(
        tester.getSize(blip).height,
        greaterThanOrEqualTo(kMinInteractiveDimension),
      );
    });

    testWidgets('a desktop draws a five-minute event to the mouse-sized '
        'minimum', (tester) async {
      await pumpAt(
        tester,
        _grid(days: [_today], events: [_blip], onEventTap: (_) {}),
      );
      expect(
        tester.getSize(blip).height,
        minimumBlockMinutes * 56 / 60 - blockGap,
      );
    }, variant: TargetPlatformVariant.desktop());

    testWidgets("a phone week's columns are each a target wide, with the "
        'hours in a narrow gutter', (tester) async {
      await pumpAt(
        tester,
        _grid(
          days: week,
          now: _now,
          onSlotTap: (_) {},
          onEventTap: (_) {},
          onDayTap: (_) {},
        ),
        size: narrowViewport,
      );
      // Measured, not left to the guideline, which skips the headers and the
      // last column for touching the screen's edge.
      for (final key in [
        for (final day in week)
          ValueKey('calendar_day_header_${CalendarDates.key(day)}'),
        const ValueKey('calendar_slot_2026-10-03_13'),
        const ValueKey('calendar_event_3_2026-09-29'),
        const ValueKey('calendar_event_4_2026-09-29'),
      ]) {
        final size = tester.getSize(find.byKey(key));
        expect(
          size.shortestSide,
          greaterThanOrEqualTo(kMinInteractiveDimension),
          reason: '$key is $size',
        );
      }
      expect(find.text('12p'), findsOneWidget);
      expect(find.text('12 PM'), findsNothing);
      // The now line stays; its time has no room in the gutter.
      expect(find.byKey(const ValueKey('calendar_now_line')), findsOneWidget);
      expect(find.text('3:40pm'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a phone day and a wide week keep the full hour labels', (
      tester,
    ) async {
      await pumpAt(tester, _grid(days: [_today]), size: narrowViewport);
      expect(find.text('12 PM'), findsOneWidget);
      await pumpAt(tester, _grid(days: week), size: wideViewport);
      expect(find.text('12 PM'), findsOneWidget);
    });

    testWidgets("a phone week's overlapping events share one target that "
        'opens the day', (tester) async {
      final opened = <DateTime>[];
      final events = <CalendarEventItem>[];
      await pumpAt(
        tester,
        _grid(days: week, onEventTap: events.add, onDayTap: opened.add),
        size: narrowViewport,
      );
      final handle = tester.ensureSemantics();

      expect(
        tester.getSemantics(crowd),
        isSemantics(
          isButton: true,
          hasTapAction: true,
          label: '2 events, show Tuesday, September 29',
        ),
      );
      // The blocks still read, but neither is a button of its own.
      expect(
        tester.getSemantics(lunch),
        isSemantics(label: 'Lunch with Sam, 12:30 – 1:30 PM'),
      );
      handle.dispose();

      await tester.tap(lunch);
      expect(opened, [_today]);
      expect(events, isEmpty);
      // An event on its own in the column keeps its own tap.
      await tester.tap(
        find.byKey(const ValueKey('calendar_event_3_2026-09-29')),
      );
      expect(events, [_vet]);
    });

    testWidgets('overlapping events with room for a target each keep their '
        'own taps', (tester) async {
      final events = <CalendarEventItem>[];
      for (final (days, size) in [
        (week, wideViewport),
        ([_today], narrowViewport),
      ]) {
        await pumpAt(
          tester,
          _grid(days: days, onEventTap: events.add, onDayTap: (_) {}),
          size: size,
        );
        expect(crowd, findsNothing);
        await tester.tap(lunch);
      }
      expect(events, [_lunch, _lunch]);
    });

    testWidgets('a desktop week in a narrow window keeps its gutter, and '
        'leaves narrow lanes their own taps', (tester) async {
      final events = <CalendarEventItem>[];
      await pumpAt(
        tester,
        _grid(days: week, now: _now, onEventTap: events.add, onDayTap: (_) {}),
        size: narrowViewport,
      );
      expect(find.text('12 PM'), findsOneWidget);
      expect(find.text('3:40pm'), findsOneWidget);
      expect(crowd, findsNothing);
      await tester.tap(lunch);
      expect(events, [_lunch]);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('a week with no day to open leaves narrow lanes their own '
        'taps', (tester) async {
      final events = <CalendarEventItem>[];
      await pumpAt(
        tester,
        _grid(days: week, onEventTap: events.add),
        size: narrowViewport,
      );
      expect(crowd, findsNothing);
      await tester.tap(lunch);
      expect(events, [_lunch]);
    });

    testWidgets('an all-day overflow line says what it opens', (tester) async {
      DateTime? opened;
      await pumpAt(
        tester,
        _grid(
          days: week,
          events: [_garden, ..._moreAllDay],
          onDayTap: (d) => opened = d,
        ),
        size: narrowViewport,
      );
      final handle = tester.ensureSemantics();
      final more = find.byKey(
        const ValueKey('calendar_all_day_more_2026-09-29'),
      );
      expect(
        tester.getSemantics(more),
        isSemantics(
          isButton: true,
          hasTapAction: true,
          label: '2 more, show Tuesday, September 29',
        ),
      );
      handle.dispose();
      await tester.tap(more);
      expect(opened, _today);
    });

    testLargeText("a phone week's narrow gutter scales its labels down "
        'rather than clip them', (tester, size) async {
      await pumpAt(
        tester,
        _grid(days: week, onSlotTap: (_) {}, onDayTap: (_) {}),
        size: size,
      );
      expect(tester.takeException(), isNull);
      if (size == narrowViewport) {
        final gutter = tester.getSize(find.byType(TimeGridHourGutter)).width;
        for (final label in ['12p', 'All\nday']) {
          final box = find.ancestor(
            of: find.text(label),
            matching: find.byType(FittedBox),
          );
          expect(tester.getSize(box).width, lessThanOrEqualTo(gutter));
        }
      }
    });
  });

  group('an empty day (#2538)', () {
    testBothViewports('keeps its timeline and offers to add an event', (
      tester,
      size,
    ) async {
      var added = 0;
      DateTime? start;
      await pumpAt(
        tester,
        _grid(
          days: [_today],
          events: const [],
          onAddEvent: () => added++,
          onSlotTap: (s) => start = s,
        ),
        size: size,
      );
      expect(find.text('Free day'), findsOneWidget);
      expect(find.text('Nothing scheduled'), findsOneWidget);
      expect(find.text('No all-day events'), findsOneWidget);
      expect(find.byKey(const ValueKey('calendar_now_line')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('calendar_day_add')));
      expect(added, 1);
      // The hours around the notice still create at their hour.
      await tester.tap(
        find.byKey(const ValueKey('calendar_slot_2026-09-29_11')),
      );
      expect(start, DateTime(2026, 9, 29, 11));
      expect(tester.takeException(), isNull);
    });

    testWidgets('an all-day event alone is not a free day', (tester) async {
      await pumpAt(
        tester,
        _grid(days: [_today], events: [_garden], onAddEvent: () {}),
      );
      expect(find.text('Free day'), findsNothing);
    });

    testWidgets('says nothing while loading, or across a week', (tester) async {
      await pumpAt(
        tester,
        _grid(
          days: [_today],
          events: const [],
          isLoading: true,
          onAddEvent: () {},
        ),
      );
      expect(find.text('Free day'), findsNothing);
      await pumpAt(
        tester,
        _grid(
          days: CalendarDates.weekOf(_today),
          events: const [],
          onAddEvent: () {},
        ),
      );
      expect(find.text('Free day'), findsNothing);
    });

    for (final size in [narrowViewport, wideViewport]) {
      testWidgets('survives text at twice the size at $size', (tester) async {
        await pumpAt(
          tester,
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2)),
              child: _grid(days: [_today], events: const [], onAddEvent: () {}),
            ),
          ),
          size: size,
        );
        expect(find.text('Free day'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testBothViewports('its button is a labeled, full-size target', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        _grid(days: [_today], events: const [], onAddEvent: () {}),
        size: size,
      );
      final handle = tester.ensureSemantics();
      final button = tester.getSize(
        find.byKey(const ValueKey('calendar_day_add')),
      );
      expect(button.height, greaterThanOrEqualTo(48));
      final semantics = tester
          .getSemantics(find.byKey(const ValueKey('calendar_day_add')))
          .getSemanticsData();
      expect(semantics.label, 'Add an event');
      expect(semantics.flagsCollection.isButton, isTrue);
      expect(semantics.hasAction(SemanticsAction.tap), isTrue);
      handle.dispose();
    });
  });

  // #2886: the dashed "New event at" hint is a live hover and nothing else. It
  // goes when the span changes under a resting pointer, stays off while a
  // button is held (a drag is a swipe, not a create), and goes once its slot
  // is tapped.
  group('the hover hint', () {
    int ghosts() => find
        .descendant(
          of: find.byType(CalendarTimeGrid),
          matching: find.byIcon(QuarkIcons.add),
        )
        .evaluate()
        .length;

    Offset slot(WidgetTester tester, DateTime day, int hour) =>
        tester.getCenter(
          find.byKey(ValueKey('calendar_slot_${CalendarDates.key(day)}_$hour')),
        );

    Future<TestGesture> mouseAt(WidgetTester tester, Offset at) async {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: at);
      addTearDown(mouse.removePointer);
      await tester.pump();
      return mouse;
    }

    testWidgets('clears when the span changes', (tester) async {
      final week = CalendarDates.weekOf(_today);
      await pumpAt(tester, _grid(days: week, onSlotTap: (_) {}));
      await mouseAt(tester, slot(tester, _today, 13));
      expect(ghosts(), 1);

      final next = [for (final d in week) CalendarDates.addDays(d, 7)];
      await pumpAt(tester, _grid(days: next, onSlotTap: (_) {}));
      expect(ghosts(), 0);
    });

    testWidgets('clears when its slot is tapped', (tester) async {
      DateTime? tapped;
      await pumpAt(
        tester,
        _grid(
          days: CalendarDates.weekOf(_today),
          onSlotTap: (start) => tapped = start,
        ),
      );
      final at = slot(tester, _today, 13);
      final mouse = await mouseAt(tester, at);
      expect(ghosts(), 1);
      await mouse.down(at);
      await mouse.up();
      await tester.pump();
      expect(tapped, DateTime(2026, 9, 29, 13));
      expect(ghosts(), 0);
    });

    // #3558: each slot used to keep its own `_hovered`, so a hover delivered
    // after the press re-lit the slot the pointer had left, and a missed exit
    // left that hint painted. A week never shows more than one, and a press,
    // a drag, a scroll, or a new week leaves none.
    int hintsOn(DateTime day, int hour) => find
        .descendant(
          of: find.byKey(
            ValueKey('calendar_slot_${CalendarDates.key(day)}_$hour'),
          ),
          matching: find.byIcon(QuarkIcons.add),
        )
        .evaluate()
        .length;

    Future<void> lateHover(WidgetTester tester, Offset at) {
      // Its time is before the press, the way a queued hover arrives late.
      return tester.sendEventToBinding(
        PointerHoverEvent(
          timeStamp: Duration.zero,
          pointer: 1,
          device: 1,
          kind: PointerDeviceKind.mouse,
          position: at,
        ),
      );
    }

    testBothViewports(
      'keeps at most one hint, only on the slot under the pointer',
      (tester, size) async {
        final week = CalendarDates.weekOf(_today);
        final sunday = week.first;
        final wednesday = week[3];
        final saturday = week.last;
        await pumpAt(
          tester,
          _grid(days: week, onSlotTap: (_) {}),
          size: size,
        );

        final mouse = await mouseAt(tester, slot(tester, sunday, 13));
        expect(ghosts(), 1);
        expect(hintsOn(sunday, 13), 1);

        await mouse.moveTo(slot(tester, wednesday, 14));
        await tester.pump();
        expect(ghosts(), 1);
        expect(hintsOn(sunday, 13), 0);
        expect(hintsOn(wednesday, 14), 1);

        await mouse.moveTo(slot(tester, saturday, 15));
        await tester.pump();
        expect(ghosts(), 1);
        expect(hintsOn(wednesday, 14), 0);
        expect(hintsOn(saturday, 15), 1);

        // Off the timeline, onto the weekday headings.
        await mouse.moveTo(const Offset(4, 4));
        await tester.pump();
        expect(ghosts(), 0);
        expect(hintsOn(saturday, 15), 0);
      },
    );

    testBothViewports(
      'drops the hint on a press, and a late hover cannot bring it back',
      (tester, size) async {
        final week = CalendarDates.weekOf(_today);
        final sunday = week.first;
        final saturday = week.last;
        await pumpAt(
          tester,
          _grid(days: week, onSlotTap: (_) {}),
          size: size,
        );
        final start = slot(tester, sunday, 13);
        final mouse = await mouseAt(tester, start);
        expect(hintsOn(sunday, 13), 1);

        await mouse.down(start, timeStamp: const Duration(seconds: 1));
        await tester.pump();
        await lateHover(tester, start);
        await tester.pump();
        expect(ghosts(), 0);
        expect(hintsOn(sunday, 13), 0);

        final end = slot(tester, saturday, 15);
        for (var step = 1; step <= 6; step++) {
          await mouse.moveTo(
            Offset.lerp(start, end, step / 6)!,
            timeStamp: Duration(milliseconds: 1000 + step * 40),
          );
          await tester.pump();
          expect(ghosts(), 0);
        }
        await mouse.up(timeStamp: const Duration(seconds: 2));
        await tester.pump();
        expect(ghosts(), 0);

        // The same queued hover, delivered after the button is up.
        await lateHover(tester, end);
        await tester.pump();
        expect(ghosts(), 0);
        expect(hintsOn(sunday, 13), 0);
        expect(hintsOn(saturday, 15), 0);

        // Moving again is a hover again (#2886).
        await mouse.moveBy(
          const Offset(0, 2),
          timeStamp: const Duration(seconds: 3),
        );
        await tester.pump();
        expect(ghosts(), 1);

        final next = [for (final day in week) CalendarDates.addDays(day, 7)];
        await pumpAt(
          tester,
          _grid(days: next, onSlotTap: (_) {}),
          size: size,
        );
        expect(ghosts(), 0);
      },
    );

    testWidgets('clears the hint when the press is canceled', (tester) async {
      final sunday = CalendarDates.weekOf(_today).first;
      await pumpAt(
        tester,
        _grid(days: CalendarDates.weekOf(_today), onSlotTap: (_) {}),
      );
      final start = slot(tester, sunday, 13);
      final mouse = await mouseAt(tester, start);
      await mouse.down(start, timeStamp: const Duration(seconds: 1));
      await lateHover(tester, start);
      await tester.pump();
      await mouse.cancel(timeStamp: const Duration(seconds: 2));
      await tester.pump();
      expect(ghosts(), 0);
      expect(hintsOn(sunday, 13), 0);
    });

    testBothViewports('clears the hint when the timeline scrolls', (
      tester,
      size,
    ) async {
      final sunday = CalendarDates.weekOf(_today).first;
      await pumpAt(
        tester,
        _grid(days: CalendarDates.weekOf(_today), onSlotTap: (_) {}),
        size: size,
      );
      final at = slot(tester, sunday, 13);
      await mouseAt(tester, at);
      expect(ghosts(), 1);

      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: at,
          scrollDelta: const Offset(0, 200),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pump();
      expect(ghosts(), 0);
      expect(hintsOn(sunday, 13), 0);
    });
  });

  group('move and resize (#2526)', () {
    final week = CalendarDates.weekOf(_today);
    final vet = find.byKey(const ValueKey('calendar_event_3_2026-09-29'));
    final preview = find.byKey(const ValueKey('calendar_drag_preview'));
    DateTime at(int day, int hour, [int minute = 0]) =>
        DateTime(2026, 9, day, hour, minute);

    /// A grid of [days] holding [_vet] alone, whose moves land in the list
    /// it returns.
    Future<List<(CalendarEventItem, DateTime, DateTime)>> pumpVet(
      WidgetTester tester,
      List<DateTime> days,
      Size size,
    ) async {
      final moves = <(CalendarEventItem, DateTime, DateTime)>[];
      await pumpAt(
        tester,
        _grid(
          days: days,
          events: [_vet],
          onEventTap: (_) {},
          onEventReschedule: (item, start, end) =>
              moves.add((item, start, end)),
        ),
        size: size,
      );
      return moves;
    }

    /// Presses [key] with Alt held, and Shift too with [shift].
    Future<void> altArrow(
      WidgetTester tester,
      LogicalKeyboardKey key, {
      bool shift = false,
    }) async {
      final held = [
        LogicalKeyboardKey.altLeft,
        if (shift) LogicalKeyboardKey.shiftLeft,
      ];
      for (final modifier in held) {
        await tester.sendKeyDownEvent(modifier);
      }
      await tester.sendKeyEvent(key);
      for (final modifier in held.reversed) {
        await tester.sendKeyUpEvent(modifier);
      }
      await tester.pump();
    }

    group('TimeGridEventMover.shift', () {
      test('moves the start and the end by the same minutes', () {
        final moved = TimeGridEventMover.shift(_vet, week, minutes: -30);
        expect(moved.start, at(29, 15, 30));
        expect(moved.end, at(29, 16, 15));
        expect(moved.title, 'Vet');
      });

      test('keeps the start on a date on show', () {
        // Tuesday is the third of the week's seven dates.
        expect(
          TimeGridEventMover.shift(_vet, week, dayShift: 9).start,
          DateTime(2026, 10, 3, 16),
        );
        expect(
          TimeGridEventMover.shift(_vet, week, dayShift: -9).start,
          at(27, 16),
        );
        expect(
          TimeGridEventMover.shift(_vet, [_today], dayShift: 1).start,
          at(29, 16),
        );
        // An event that started before the span stays on its date.
        expect(
          TimeGridEventMover.shift(_vet, [at(30, 0)], dayShift: 1).start,
          at(29, 16),
        );
      });

      test('keeps the start on its own date', () {
        final up = TimeGridEventMover.shift(_vet, week, minutes: -24 * 60);
        expect(up.start, at(29, 0));
        expect(up.end, at(29, 0, 45));
        final down = TimeGridEventMover.shift(_vet, week, minutes: 24 * 60);
        expect(down.start, at(29, 23, 45));
        expect(down.end, at(30, 0, 30));
      });

      test('a resize moves the end alone and never reaches the start', () {
        final longer = TimeGridEventMover.shift(
          _vet,
          week,
          minutes: 30,
          resize: true,
        );
        expect(longer.start, at(29, 16));
        expect(longer.end, at(29, 17, 15));
        final shortest = TimeGridEventMover.shift(
          _vet,
          week,
          minutes: -600,
          resize: true,
        );
        expect(shortest.start, at(29, 16));
        expect(shortest.end, at(29, 16, 15));
        // Five minutes cannot lose a step.
        expect(
          TimeGridEventMover.shift(_blip, week, minutes: -15, resize: true),
          _blip,
        );
      });
    });

    testBothViewports('a held event drags to a new time in 15-minute steps', (
      tester,
      size,
    ) async {
      final moves = await pumpVet(tester, [_today], size);
      final hour = size == narrowViewport ? 64.0 : 56.0;
      final gesture = await tester.startGesture(
        tester.getTopLeft(vet) + const Offset(20, 8),
      );
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      // Just over half an hour, which is two steps.
      await gesture.moveBy(Offset(0, hour * 0.56));
      await tester.pump();
      expect(preview, findsOneWidget);
      expect(moves, isEmpty);

      await gesture.up();
      await tester.pump();
      expect(preview, findsNothing);
      expect(moves, [(_vet, at(29, 16, 30), at(29, 17, 15))]);
      expect(tester.takeException(), isNull);
    });

    testWidgets("a hold on an event's bottom edge drags its end alone", (
      tester,
    ) async {
      final moves = await pumpVet(tester, [_today], narrowViewport);
      final gesture = await tester.startGesture(
        tester.getBottomLeft(vet) + const Offset(20, -6),
      );
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await gesture.moveBy(const Offset(0, 32));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(moves, [(_vet, at(29, 16), at(29, 17, 15))]);
    });

    testWidgets('a swipe over an event scrolls and moves nothing', (
      tester,
    ) async {
      final moves = await pumpVet(tester, [_today], narrowViewport);
      final before = tester.getTopLeft(vet).dy;
      await tester.drag(vet, const Offset(0, -80));
      await tester.pump();
      expect(tester.getTopLeft(vet).dy, lessThan(before));
      expect(moves, isEmpty);
    });

    testWidgets('a held event let go where it was moves nothing', (
      tester,
    ) async {
      final moves = await pumpVet(tester, [_today], narrowViewport);
      final gesture = await tester.startGesture(tester.getCenter(vet));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await gesture.moveBy(const Offset(0, 4));
      await gesture.up();
      await tester.pump();
      expect(moves, isEmpty);
      expect(preview, findsNothing);
    });

    testBothViewports(
      'pressing Escape during a drag leaves the event at its original times',
      (tester, size) async {
        final moves = <(CalendarEventItem, DateTime, DateTime)>[];
        var events = [_vet];
        await pumpAt(
          tester,
          StatefulBuilder(
            builder: (context, setState) => _grid(
              days: week,
              events: events,
              onEventTap: (_) {},
              onEventReschedule: (item, start, end) => setState(() {
                moves.add((item, start, end));
                events = [item.rescheduled(start, end)];
              }),
            ),
          ),
          size: size,
        );
        final gesture = await tester.startGesture(
          tester.getTopLeft(vet) + const Offset(4, 4),
        );
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
        final hour = size == narrowViewport ? 64.0 : 56.0;
        await gesture.moveBy(Offset(0, hour));
        await tester.pump();
        expect(preview, findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await gesture.up();
        await tester.pump();

        expect(moves, isEmpty);
        expect(events.single.start, at(29, 16));
        expect(events.single.end, at(29, 16, 45));
        expect(
          find.byKey(const ValueKey('calendar_event_3_2026-09-29')),
          findsOneWidget,
        );
        expect(preview, findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('a mouse drags an event to another day and time at once', (
      tester,
    ) async {
      final moves = await pumpVet(tester, week, wideViewport);
      final column = tester.getSize(
        find.byKey(const ValueKey('calendar_slot_2026-09-29_16')),
      );
      final gesture = await tester.startGesture(
        tester.getTopLeft(vet) + const Offset(20, 8),
        kind: PointerDeviceKind.mouse,
      );
      // In two moves, as a hand makes many: the move that starts a drag
      // reports only the way that won it.
      await gesture.moveBy(Offset(column.width / 2, 14));
      await gesture.moveBy(Offset(column.width / 2, 14));
      await tester.pump();
      expect(
        tester.getTopLeft(preview).dx,
        greaterThan(tester.getTopRight(vet).dx),
      );
      await gesture.up();
      await tester.pump();
      expect(moves, [(_vet, at(30, 16, 30), at(30, 17, 15))]);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets("a mouse drags an event's bottom edge to resize it", (
      tester,
    ) async {
      final moves = await pumpVet(tester, week, wideViewport);
      final gesture = await tester.startGesture(
        tester.getBottomLeft(vet) + const Offset(20, -3),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(0, -28));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(moves, [(_vet, at(29, 16), at(29, 16, 15))]);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('Alt and an arrow move the focused event, and with '
        'Shift its end', (tester) async {
      final moves = await pumpVet(tester, [_today], wideViewport);
      Focus.of(tester.element(find.text('Vet'))).requestFocus();
      await tester.pump();

      await altArrow(tester, LogicalKeyboardKey.arrowDown);
      await altArrow(tester, LogicalKeyboardKey.arrowUp);
      await altArrow(tester, LogicalKeyboardKey.arrowDown, shift: true);
      await altArrow(tester, LogicalKeyboardKey.arrowUp, shift: true);
      // A Day has no other date to move to.
      await altArrow(tester, LogicalKeyboardKey.arrowRight);
      expect(moves, [
        (_vet, at(29, 16, 15), at(29, 17)),
        (_vet, at(29, 15, 45), at(29, 16, 30)),
        (_vet, at(29, 16), at(29, 17)),
        (_vet, at(29, 16), at(29, 16, 30)),
      ]);
    });

    testWidgets('the focus follows an event the keys move to another day', (
      tester,
    ) async {
      var events = [_vet];
      await pumpAt(
        tester,
        StatefulBuilder(
          builder: (context, setState) => _grid(
            days: week,
            events: events,
            onEventTap: (_) {},
            onEventReschedule: (item, start, end) =>
                setState(() => events = [item.rescheduled(start, end)]),
          ),
        ),
        size: wideViewport,
      );
      Focus.of(tester.element(find.text('Vet'))).requestFocus();
      await tester.pump();

      await altArrow(tester, LogicalKeyboardKey.arrowRight);
      await altArrow(tester, LogicalKeyboardKey.arrowRight);
      await altArrow(tester, LogicalKeyboardKey.arrowLeft);
      await altArrow(tester, LogicalKeyboardKey.arrowDown);
      expect(events.single.start, at(30, 16, 15));
      expect(
        find.byKey(const ValueKey('calendar_event_3_2026-09-30')),
        findsOneWidget,
      );
    });

    group('keyboard and screen reader access (#3185)', () {
      for (final (name, size) in [
        ('narrow', narrowViewport),
        ('wide', wideViewport),
      ]) {
        testWidgets('Tab reaches an event past the empty hours on a $name '
            'week', (tester) async {
          // The hours and headings take taps too, as on the page.
          await pumpAt(
            tester,
            _grid(
              days: week,
              events: [_vet],
              onSlotTap: (_) {},
              onDayTap: (_) {},
              onEventTap: (_) {},
              onEventReschedule: (_, _, _) {},
            ),
            size: size,
          );
          final focus = Focus.of(tester.element(find.text('Vet')));
          for (var i = 0; i < 16 && !focus.hasPrimaryFocus; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pump();
          }
          expect(focus.hasPrimaryFocus, isTrue);
        });
      }

      testWidgets('a screen reader hears the keys and moves the event with '
          'its actions', (tester) async {
        final handle = tester.ensureSemantics();
        final moves = await pumpVet(tester, week, wideViewport);
        final node = tester.getSemantics(vet);
        final data = node.getSemanticsData();
        expect(data.label, contains('Vet'));
        expect(data.hint, contains('Alt'));
        final actions = {
          for (final id in data.customSemanticsActionIds!)
            CustomSemanticsAction.getAction(id)!.label: id,
        };
        expect(actions.keys, [
          'Move 15 minutes earlier',
          'Move 15 minutes later',
          'Move to the previous day',
          'Move to the next day',
          'Shorten by 15 minutes',
          'Extend by 15 minutes',
        ]);
        for (final label in ['Move 15 minutes later', 'Move to the next day']) {
          node.owner!.performAction(
            node.id,
            SemanticsAction.customAction,
            actions[label],
          );
          await tester.pump();
        }
        expect(moves, [
          (_vet, at(29, 16, 15), at(29, 17)),
          (_vet, at(30, 16), at(30, 16, 45)),
        ]);
        expect(tester.takeAnnouncements().map((a) => a.message), [
          'Vet, 4:15 – 5:00 PM',
          'Vet, Wed, Sep 30, 4:00 – 4:45 PM',
        ]);
        handle.dispose();
      });

      testWidgets('a Day offers no move to another day', (tester) async {
        final handle = tester.ensureSemantics();
        await pumpVet(tester, [_today], narrowViewport);
        final ids = tester
            .getSemantics(vet)
            .getSemanticsData()
            .customSemanticsActionIds!;
        expect(
          ids.map((id) => CustomSemanticsAction.getAction(id)!.label),
          isNot(contains('Move to the next day')),
        );
        handle.dispose();
      });

      testWidgets('a mouse hovering an event is told the keys', (tester) async {
        await pumpVet(tester, week, wideViewport);
        expect(
          find.byWidgetPredicate(
            (w) => w is Tooltip && (w.message ?? '').contains('Alt'),
          ),
          findsOneWidget,
        );
      }, variant: TargetPlatformVariant.desktop());
    });

    testWidgets('without a handler an event stays where it is', (tester) async {
      await pumpAt(
        tester,
        _grid(days: [_today], events: [_vet], onEventTap: (_) {}),
        size: narrowViewport,
      );
      expect(find.byType(TimeGridEventMover), findsNothing);
      final gesture = await tester.startGesture(tester.getCenter(vet));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await gesture.moveBy(const Offset(0, 64));
      await tester.pump();
      expect(preview, findsNothing);
      await gesture.up();
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('an event of a followed calendar neither drags nor moves '
        'from the keyboard', (tester) async {
      final moves = <CalendarEventItem>[];
      final followed = CalendarEventItem(
        eventId: _vet.eventId,
        title: _vet.title,
        start: _vet.start,
        end: _vet.end,
        readOnly: true,
      );
      await pumpAt(
        tester,
        _grid(
          days: [_today],
          events: [followed],
          onEventTap: (_) {},
          onEventReschedule: (item, _, _) => moves.add(item),
        ),
        size: wideViewport,
      );
      expect(find.byType(TimeGridEventMover), findsNothing);
      final gesture = await tester.startGesture(tester.getCenter(vet));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await gesture.moveBy(const Offset(0, 64));
      await tester.pump();
      expect(preview, findsNothing);
      await gesture.up();
      await tester.pump();
      Focus.maybeOf(tester.element(find.text('Vet')))?.requestFocus();
      await tester.pump();
      await altArrow(tester, LogicalKeyboardKey.arrowDown);
      expect(moves, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  for (final (name, days) in [
    ('day', [_today]),
    ('week', CalendarDates.weekOf(_today)),
  ]) {
    testTextScales('a $name holds together', (tester, size) async {
      await pumpAt(
        tester,
        _grid(
          days: days,
          now: _now,
          onSlotTap: (_) {},
          onEventTap: (_) {},
          onDayTap: (_) {},
        ),
        size: size,
      );
      await expectHoldsTogether(tester, size);
    });
  }

  testTextScales('an empty day holds together', (tester, size) async {
    await pumpAt(
      tester,
      _grid(days: [_today], events: const [], onAddEvent: () {}),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });

  // #4835: a block with room shows whose the event is; a short one does not.
  testBothViewports('a tall block shows whose the event is', (
    tester,
    size,
  ) async {
    CalendarEventItem forAda(CalendarEventItem item) => CalendarEventItem(
      eventId: item.eventId,
      title: item.title,
      start: item.start,
      end: item.end,
      people: const ['ada'],
    );
    final long = forAda(_at(5, 'Piano recital', 12, 0, 120));
    final short = forAda(_at(6, 'Quick call', 16, 0, 15));
    await pumpAt(
      tester,
      _grid(days: [_today], events: [long, short]),
      size: size,
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(ValueKey('calendar_event_${long.key}')),
        matching: find.byType(CalendarEventPeople),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(ValueKey('calendar_event_${short.key}')),
        matching: find.byType(CalendarEventPeople),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });
}
