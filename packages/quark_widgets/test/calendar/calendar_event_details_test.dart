import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/calendar/calendar_event_details/event_details_notes.dart';
import 'package:quark_widgets/src/calendar/calendar_event_details/event_note_links.dart';

import '../support/pump.dart';

/// The read-first calendar event details view (#4823): title, human-readable
/// when, people, repeat sentence, reminder, tappable place, notes with links
/// and phone numbers, owner, and Edit / Copy / Delete / Close actions.
void main() {
  final today = DateTime(2026, 12, 15);
  final tomorrow = CalendarEventItem(
    eventId: 7,
    title: 'Dentist appointment',
    start: DateTime(2026, 12, 16, 15),
    end: DateTime(2026, 12, 16, 16),
    colorIndex: 1,
    location: '123 Oak St, Suite 200',
    repeat: CalendarRepeat.weekly,
    repeatUntil: DateTime(2027, 3, 1),
    reminderMinutes: 60,
    people: const ['ada', 'sam'],
  );

  testBothViewports(
    'shows every detail and calls Edit, Copy, Delete, Close and place',
    (tester, size) async {
      final actions = <String>[];
      final places = <String>[];
      final links = <Uri>[];
      final phones = <String>[];

      await pumpAt(
        tester,
        CalendarEventDetails(
          event: tomorrow,
          today: today,
          notes:
              'Bring forms from https://clinic.example.com/intake or call '
              '(555) 234-5678.',
          owner: 'ada',
          onEdit: () => actions.add('edit'),
          onCopy: () => actions.add('copy'),
          onDelete: () => actions.add('delete'),
          onClose: () => actions.add('close'),
          onOpenPlace: places.add,
          onOpenLink: links.add,
          onCallPhone: phones.add,
        ),
        size: size,
      );

      expect(find.text('Dentist appointment'), findsOneWidget);
      expect(
        find.text('Tomorrow, Wed Dec 16 · 3:00 – 4:00 PM'),
        findsOneWidget,
      );
      expect(find.text('For ada and sam'), findsOneWidget);
      expect(find.byType(CalendarEventPeople), findsOneWidget);
      expect(
        find.text('Every week on Wednesday until Mar 1, 2027.'),
        findsOneWidget,
      );
      expect(find.text('1 hour before'), findsOneWidget);
      expect(find.text('123 Oak St, Suite 200'), findsOneWidget);
      expect(find.text('Added by ada'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('event_details_place')));
      await tester.tap(find.byKey(const ValueKey('event_details_edit')));
      await tester.tap(find.byKey(const ValueKey('event_details_copy')));
      await tester.tap(find.byKey(const ValueKey('event_details_delete')));
      await tester.tap(find.byKey(const ValueKey('event_details_close')));

      expect(places, ['123 Oak St, Suite 200']);
      expect(actions, ['edit', 'copy', 'delete', 'close']);

      await tester.ensureVisible(find.byType(EventDetailsNotes));
      await tester.pump();
      await tester.tapOnText(
        find.textRange.ofSubstring('https://clinic.example.com/intake'),
      );
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, -120),
      );
      await tester.pump();
      await tester.tapOnText(find.textRange.ofSubstring('(555) 234-5678'));
      expect(links, [Uri.parse('https://clinic.example.com/intake')]);
      expect(phones, ['5552345678']);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports('renders all-day, multi-day and household events', (
    tester,
    size,
  ) async {
    final trip = CalendarEventItem(
      eventId: 12,
      title: 'Winter break',
      start: DateTime(2026, 12, 20),
      end: DateTime(2026, 12, 24),
      allDay: true,
      colorIndex: null,
      reminderMinutes: 900,
      household: true,
    );

    await pumpAt(
      tester,
      CalendarEventDetails(event: trip, today: today, onClose: () {}),
      size: size,
    );

    expect(find.text('Winter break'), findsOneWidget);
    expect(find.text('Dec 20 – 23 · All day'), findsOneWidget);
    expect(find.text('For everyone'), findsOneWidget);
    expect(find.text('Day before, 9 AM'), findsOneWidget);
    expect(find.byKey(const ValueKey('event_details_place')), findsNothing);
    expect(find.byKey(const ValueKey('event_details_edit')), findsNothing);
    expect(find.byKey(const ValueKey('event_details_copy')), findsNothing);
    expect(find.byKey(const ValueKey('event_details_delete')), findsNothing);
    expect(find.byKey(const ValueKey('event_details_close')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hides people row when showPeople is false', (tester) async {
    await pumpAt(
      tester,
      CalendarEventDetails(
        event: tomorrow,
        today: today,
        showPeople: false,
        onClose: () {},
      ),
    );
    expect(find.text('For ada and sam'), findsNothing);
    expect(find.byType(CalendarEventPeople), findsNothing);
  });

  testWidgets('renders optional photos slot and busy/error state', (
    tester,
  ) async {
    var tapped = 0;
    await pumpAt(
      tester,
      CalendarEventDetails(
        event: tomorrow,
        today: today,
        photos: const SizedBox(
          key: ValueKey('details_photos_slot'),
          height: 40,
        ),
        isBusy: true,
        error: "Couldn't delete the event.",
        onEdit: () => tapped++,
        onCopy: () => tapped++,
        onDelete: () => tapped++,
        onClose: () => tapped++,
      ),
    );
    expect(find.byKey(const ValueKey('details_photos_slot')), findsOneWidget);
    expect(find.text("Couldn't delete the event."), findsOneWidget);
    expect(find.byType(QuarkLoader), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('event_details_edit')));
    await tester.tap(find.byKey(const ValueKey('event_details_copy')));
    await tester.tap(find.byKey(const ValueKey('event_details_delete')));
    await tester.tap(find.byKey(const ValueKey('event_details_close')));
    expect(tapped, 0);
  });

  testTextScales('holds together with all fields at large text sizes', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      CalendarEventDetails(
        event: tomorrow,
        today: today,
        notes:
            'Bring the referral letter and insurance card.\n'
            'Ask about parking in the north garage.',
        owner: 'ada',
        onEdit: () {},
        onCopy: () {},
        onDelete: () {},
        onClose: () {},
        onOpenPlace: (_) {},
      ),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });

  testLargeText('tappable notes links and phones survive 200% text', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      CalendarEventDetails(
        event: tomorrow,
        today: today,
        notes:
            'See https://clinic.example.com/forms or dial +1 (555) 234-5678.',
        owner: 'ada',
        onEdit: () {},
        onCopy: () {},
        onDelete: () {},
        onClose: () {},
        onOpenPlace: (_) {},
        onOpenLink: (_) {},
        onCallPhone: (_) {},
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expectNoClippedText(tester);
  });

  group('EventNoteLinks', () {
    test('detects links and phone numbers without overlapping', () {
      const notes =
          'Portal: www.clinic.example.com/1-800-555-0199 '
          'Desk: (555) 234-5678, local 555-0199, intl +44 20 7946 0958, '
          'bare 5551234567, wrapped (555-0142). '
          'Ignore 2026-12-16, 192.168.1.100, order 12345678, room 402, '
          'and \$1234567890.';
      final spans = EventNoteLinks.findIn(notes);
      expect(spans, hasLength(6));
      expect(spans[0], isA<EventNoteUrl>());
      expect(
        (spans[0] as EventNoteUrl).uri,
        Uri.parse('https://www.clinic.example.com/1-800-555-0199'),
      );
      expect(
        [for (final s in spans.skip(1)) (s as EventNotePhone).number],
        ['5552345678', '5550199', '+442079460958', '5551234567', '5550142'],
      );
    });
  });
}
