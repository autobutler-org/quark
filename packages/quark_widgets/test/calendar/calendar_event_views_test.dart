import 'dart:ui' show SemanticsAction;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/calendar/calendar_event_details/event_details_notes.dart';
import 'package:quark_widgets/src/calendar/calendar_event_details/event_note_links.dart';

import '../support/pump.dart';

void main() {
  group('CalendarEventChip', () {
    /// The one-line event chip: its two shapes, its dense size, its key, and the
    /// 48dp target it is on a touch platform.
    final timedEvent = CalendarEventItem(
      eventId: 7,
      title: 'Plumber visit',
      start: DateTime(2026, 9, 29, 9),
      end: DateTime(2026, 9, 29, 10),
    );
    final allDayEvent = CalendarEventItem(
      eventId: 8,
      title: 'Rent due',
      start: DateTime(2026, 10, 1),
      end: DateTime(2026, 10, 2),
      allDay: true,
      colorIndex: 2,
    );

    Widget buildChip(
      CalendarEventItem item, {
      bool dense = false,
      VoidCallback? onTap,
    }) => SizedBox(
      width: 160,
      child: CalendarEventChip(item: item, dense: dense, onTap: onTap),
    );

    for (final (name, dense, time) in [
      ('a timed chip shows its start time', false, findsOneWidget),
      ('a dense chip drops the time', true, findsNothing),
    ]) {
      testWidgets(name, (tester) async {
        await pumpAt(
          tester,
          Center(child: buildChip(timedEvent, dense: dense)),
        );
        expect(find.text('9am'), time);
        expect(find.text('Plumber visit'), findsOneWidget);
      });
    }

    testWidgets('an all-day chip is a filled bar with no time', (tester) async {
      await pumpAt(tester, Center(child: buildChip(allDayEvent)));
      expect(find.text('Rent due'), findsOneWidget);
      final bar = tester.widget<Ink>(
        find.ancestor(of: find.text('Rent due'), matching: find.byType(Ink)),
      );
      expect(
        (bar.decoration! as BoxDecoration).color,
        QuarkTokens.dark.eventColors[2].withValues(alpha: 0.24),
      );
    });

    test('an unknown color index falls back to the first color', () {
      expect(
        eventColor(QuarkTokens.dark, 99),
        QuarkTokens.dark.eventColors.first,
      );
      expect(eventColor(QuarkTokens.dark, 3), QuarkTokens.dark.eventColors[3]);
      // #4838: no index is the household's neutral color.
      expect(
        eventColor(QuarkTokens.light, null),
        QuarkTokens.light.householdEventColor,
      );
    });

    testWidgets('can be pressed by a screen reader', (tester) async {
      var taps = 0;
      await pumpAt(
        tester,
        Center(child: buildChip(timedEvent, onTap: () => taps++)),
      );
      final handle = tester.ensureSemantics();

      final chip = tester.getSemantics(find.byType(CalendarEventChip));
      chip.owner!.performAction(chip.id, SemanticsAction.tap);
      expect(taps, 1);
      handle.dispose();
      await expectTapTargetGuidelines(tester);
    });

    group('touch targets (#2939)', () {
      final key = find.byKey(const ValueKey('calendar_event_7_2026-09-29'));

      for (final dense in [false, true]) {
        testWidgets('a ${dense ? 'dense ' : ''}chip that takes taps '
            'answers across 48dp around its bar', (tester) async {
          var taps = 0;
          await pumpAt(
            tester,
            Center(
              child: buildChip(timedEvent, dense: dense, onTap: () => taps++),
            ),
          );
          expect(tester.getSize(key).height, kMinInteractiveDimension);
          expect(
            tester.getSize(find.byType(Ink)).height,
            dense ? CalendarEventChip.denseHeight : CalendarEventChip.height,
          );
          // Well clear of the bar, and still the chip.
          await tester.tapAt(tester.getCenter(key) + const Offset(0, 20));
          expect(taps, 1);
          await expectTapTargetGuidelines(tester);
        });
      }

      testWidgets('a chip with no tap keeps its line', (tester) async {
        await pumpAt(tester, Center(child: buildChip(timedEvent)));
        expect(tester.getSize(key).height, CalendarEventChip.height);
        await expectTapTargetGuidelines(tester);
      });

      testWidgets('a desktop keeps the mouse-sized chip', (tester) async {
        await pumpAt(
          tester,
          Center(child: buildChip(timedEvent, onTap: () {})),
        );
        expect(tester.getSize(key).height, CalendarEventChip.height);
      }, variant: TargetPlatformVariant.desktop());
    });

    for (final dense in [false, true]) {
      testTextScales('a ${dense ? 'dense ' : ''}chip holds together', (
        tester,
        size,
      ) async {
        await pumpAt(
          tester,
          Center(
            child: buildChip(timedEvent, dense: dense, onTap: () {}),
          ),
          size: size,
        );
        await expectHoldsTogether(tester, size);
      });
    }
  });

  /// The read-first calendar event details view (#4823): title, human-readable
  /// when, people, repeat sentence, reminder, tappable place, notes with links
  /// and phone numbers, owner, and Edit / Copy / Delete / Close actions.
  group('CalendarEventDetails', () {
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
  });

  /// Whose an event is (#4835): up to three avatars, then a count.
  group('CalendarEventPeople', () {
    testWidgets('draws nothing for nobody', (tester) async {
      await pumpAt(tester, const CalendarEventPeople(people: []));
      expect(find.byType(QuarkAvatar), findsNothing);
    });

    testBothViewports('shows two people as two avatars', (tester, size) async {
      await pumpAt(
        tester,
        const Center(child: CalendarEventPeople(people: ['ada', 'sam'])),
        size: size,
      );
      expect(find.byKey(const ValueKey('avatar_ada')), findsOneWidget);
      expect(find.byKey(const ValueKey('avatar_sam')), findsOneWidget);
      expect(find.byKey(const ValueKey('event_people_more')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('shows three, then counts the rest', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        const Center(
          child: CalendarEventPeople(
            people: ['ada', 'sam', 'lee', 'jo', 'max'],
          ),
        ),
        size: size,
      );
      expect(find.byType(QuarkAvatar), findsNWidgets(3));
      expect(find.byKey(const ValueKey('avatar_jo')), findsNothing);
      expect(find.text('+2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a screen reader hears whose it is', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpAt(
        tester,
        const Center(child: CalendarEventPeople(people: ['ada', 'sam'])),
      );
      expect(find.bySemanticsLabel('For ada and sam'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('pictures come from the builder', (tester) async {
      await pumpAt(
        tester,
        Center(
          child: CalendarEventPeople(
            people: const ['ada'],
            avatarBuilder: (context, name, size) => SizedBox.square(
              key: ValueKey('picture_$name'),
              dimension: size,
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('picture_ada')), findsOneWidget);
      expect(find.byType(QuarkAvatar), findsNothing);
    });

    test('words name who it is for', () {
      expect(CalendarLabels.forPeople(const []), '');
      expect(CalendarLabels.forPeople(const ['Ada']), 'For Ada');
      expect(CalendarLabels.forPeople(const ['Ada', 'Sam']), 'For Ada and Sam');
      expect(
        CalendarLabels.forPeople(const ['Ada', 'Sam', 'Lee']),
        'For Ada, Sam and Lee',
      );
      expect(
        CalendarLabels.forPeople(const ['Ada'], household: true),
        'For everyone',
      );
    });
  });

  group('CalendarEventPhotoStrip', () {
    /// The photos taken during an event: at most eight thumbnails, nothing at
    /// all without photos, and taps reported out.
    List<PhotoItem> samplePhotos(int n) => [
      for (var i = 0; i < n; i++) PhotoItem(id: 'p$i', name: 'IMG_$i.jpg'),
    ];

    Widget buildStrip({
      required List<PhotoItem> photos,
      int? total,
      ValueChanged<PhotoItem>? onOpen,
      VoidCallback? onSeeAll,
    }) => CalendarEventPhotoStrip(
      photos: photos,
      total: total,
      thumbnailBuilder: (context, photo) => ColoredBox(
        key: ValueKey('thumb_${photo.id}'),
        color: QuarkTokens.of(context).border,
      ),
      onOpen: onOpen ?? (_) {},
      onSeeAll: onSeeAll ?? () {},
    );

    testBothViewports('shows up to eight thumbnails and the total', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        buildStrip(photos: samplePhotos(12), total: 12),
        size: size,
      );
      expect(find.text('Photos from this event'), findsOneWidget);
      expect(find.text('See all 12'), findsOneWidget);
      expect(find.byKey(const ValueKey('calendar_event_photo_p0')), findsOne);
      // The row scrolls; the ninth photo is never built.
      expect(
        find.byKey(const ValueKey('calendar_event_photo_p8')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testBothViewports('draws nothing without photos', (tester, size) async {
      await pumpAt(tester, buildStrip(photos: const []), size: size);
      expect(find.byKey(const ValueKey('calendar_event_photos')), findsNothing);
      expect(find.text('Photos from this event'), findsNothing);
    });

    testWidgets('says See all without a count when every photo shows', (
      tester,
    ) async {
      await pumpAt(tester, buildStrip(photos: samplePhotos(3)));
      expect(find.text('See all'), findsOneWidget);
    });

    testWidgets('reports the photo tapped and See all', (tester) async {
      PhotoItem? opened;
      var seeAll = 0;
      await pumpAt(
        tester,
        buildStrip(
          photos: samplePhotos(2),
          onOpen: (p) => opened = p,
          onSeeAll: () => seeAll++,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('calendar_event_photo_p1')));
      expect(opened?.id, 'p1');
      await tester.tap(
        find.byKey(const ValueKey('calendar_event_photos_see_all')),
      );
      expect(seeAll, 1);
      expect(find.bySemanticsLabel('IMG_1.jpg'), findsOneWidget);
    });

    testWidgets('the event form shows the strip under the title', (
      tester,
    ) async {
      await pumpAt(
        tester,
        CalendarEventEditor(
          draft: CalendarEventDraft(
            title: 'Recital',
            start: DateTime(2025, 6, 14, 15),
            end: DateTime(2025, 6, 14, 17),
          ),
          isNew: false,
          onChanged: (_) {},
          onCancel: () {},
          photos: buildStrip(photos: samplePhotos(2)),
        ),
      );
      expect(find.byKey(const ValueKey('calendar_event_photos')), findsOne);
    });
  });
}
