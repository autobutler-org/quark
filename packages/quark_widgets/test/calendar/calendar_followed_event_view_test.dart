import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// An event of a followed calendar, to read (#4885).
void main() {
  final event = CalendarEventItem(
    eventId: 9,
    title: 'Sports day',
    start: DateTime(2026, 10, 9, 13),
    end: DateTime(2026, 10, 9, 15, 30),
    location: 'Playing fields',
    readOnly: true,
  );

  testBothViewports('says where it is from, with Copy and no Edit or Delete', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      CalendarFollowedEventView(
        event: event,
        calendarName: 'School terms',
        notes: 'Bring a water bottle.',
        onCopy: () => events.add('copy'),
        onClose: () => events.add('close'),
      ),
      size: size,
    );
    expect(find.text('Sports day'), findsOneWidget);
    expect(find.text('From School terms'), findsOneWidget);
    expect(find.text('Playing fields'), findsOneWidget);
    expect(find.text('Bring a water bottle.'), findsOneWidget);
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Delete'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('followed_event_copy')));
    await tester.tap(find.byKey(const ValueKey('followed_event_close')));
    expect(events, ['copy', 'close']);
    expect(tester.takeException(), isNull);
  });
}
