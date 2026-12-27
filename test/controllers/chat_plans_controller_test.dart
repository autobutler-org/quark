import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_plans_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/chat_plan.dart';
import 'package:quark/utils/error_text.dart';

/// The events polls ask about (#5639): how each stands against its plan, and
/// when it is read again.
void main() {
  CalendarEvent event({int hour = 13, String title = 'Picnic'}) =>
      CalendarEvent(
        id: 14,
        title: title,
        start: DateTime.utc(2026, 11, 8, hour),
        end: DateTime.utc(2026, 11, 8, hour + 2),
        location: 'Riverside',
      );
  final plan = ChatPlan.of(event());

  late List<int> reads;
  late FutureOr<CalendarEvent> Function() answer;
  var hasCalendar = true;

  ChatPlansController controller() {
    final c = ChatPlansController(
      getEvent: (id) async {
        reads.add(id);
        return answer();
      },
      hasCalendar: () => hasCalendar,
    );
    addTearDown(c.dispose);
    return c;
  }

  setUp(() {
    reads = [];
    hasCalendar = true;
    answer = event;
  });

  test('shows the plan until read, then the event as it stands', () async {
    final c = controller();
    answer = () => event(hour: 15, title: 'Picnic lunch');
    c.show({14});
    expect(c.itemFor(plan).title, 'Picnic');
    expect(c.itemFor(plan).movedFrom, isNull);

    await pumpEventQueue();
    final item = c.itemFor(plan);
    expect(item.title, 'Picnic lunch');
    expect(item.time.start, DateTime.utc(2026, 11, 8, 15).toLocal());
    expect(item.movedFrom, plan.time);
    expect(item.isCanceled, isFalse);
  });

  test('an event that has not moved says nothing', () async {
    final c = controller()..show({14});
    await pumpEventQueue();
    expect(c.itemFor(plan).movedFrom, isNull);
  });

  test('a deleted one is canceled, and a restored one is back', () async {
    answer = () => throw const ApiException(404);
    final c = controller()..show({14});
    await pumpEventQueue();
    expect(c.itemFor(plan).isCanceled, isTrue);
    expect(c.itemFor(plan).title, 'Picnic');

    answer = event;
    await c.refresh();
    expect(c.itemFor(plan).isCanceled, isFalse);
  });

  test('a failed read keeps what was known', () async {
    answer = () => event(hour: 15);
    final c = controller()..show({14});
    await pumpEventQueue();
    answer = () => throw const ApiException(500);
    await c.refresh();
    expect(c.itemFor(plan).movedFrom, plan.time);
    expect(c.itemFor(plan).isCanceled, isFalse);
  });

  test('an answer overtaken by a newer read is dropped', () async {
    final slow = Completer<CalendarEvent>();
    answer = () => slow.future;
    final c = controller()..show({14});
    answer = () => event(hour: 15);
    await c.refresh();
    slow.complete(event());
    await pumpEventQueue();
    expect(c.itemFor(plan).movedFrom, plan.time);
  });

  test('reads each event once, and none without Calendar', () async {
    final c = controller()
      ..show({14})
      ..show({14});
    await pumpEventQueue();
    expect(reads, [14]);
    c.show({14, 15});
    await pumpEventQueue();
    expect(reads, [14, 15]);

    hasCalendar = false;
    await c.refresh();
    expect(reads, [14, 15]);
  });
}
