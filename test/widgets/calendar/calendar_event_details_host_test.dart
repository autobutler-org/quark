import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/controllers/taken_span_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/calendar/calendar_event_details_host.dart';
import 'package:quark/widgets/calendar/show_calendar_event_details.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

/// The calendar event details host and modal opener (#4823): delete
/// confirmation, error handling, past-event photos (#4830), external launch
/// wiring for places/links/phones, and Escape dismissal on sheet and dialog.
void main() {
  final start = DateTime(2025, 6, 14, 15);
  final end = DateTime(2025, 6, 14, 17);
  final today = DateTime(2025, 6, 13);

  final storedEvent = CalendarEvent(
    id: 7,
    title: 'Recital',
    start: start.toUtc(),
    end: end.toUtc(),
    location: 'Civic Auditorium',
    notes: 'Tickets at https://tickets.example.com or call (555) 234-5678.',
    owner: 'ada',
    people: const ['ada'],
    reminderMinutes: 60,
  );
  final occurrence = CalendarEventItem(
    eventId: 7,
    title: 'Recital',
    start: start,
    end: end,
    location: 'Civic Auditorium',
    reminderMinutes: 60,
    people: const ['ada'],
  );

  TakenSpanController span(int count) => TakenSpanController(
    from: start,
    to: end,
    pageSize: CalendarEventPhotoStrip.maxPhotos,
    now: () => DateTime(2026),
    getPhotos: (from, to, {offset = 0, limit = 50}) async =>
        wire.PaginatedPhotosResponse(
          photos: [
            for (var i = 0; i < count && i < limit; i++)
              wire.PhotoItem(
                relPath: 'Camera/IMG_$i.jpg',
                fileName: 'IMG_$i.jpg',
                size: 1,
                mtime: 0,
                serial: '',
              ),
          ],
          total: count,
          offset: offset,
          limit: limit,
        ),
    thumbnailUrl: (path, {serial, size}) => Uri.parse('https://quark/$path'),
  );

  testWidgets('delete asks first, closes on success, and reports errors', (
    tester,
  ) async {
    var deletedId = 0;
    var closed = 0;
    var shouldFail = true;

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: CalendarEventDetailsHost(
            event: storedEvent,
            occurrence: occurrence,
            today: today,
            delete: (id) async {
              if (shouldFail) throw const ApiException(500, 'boom');
              deletedId = id;
            },
            onEdit: () {},
            onCopy: () {},
            onClose: () => closed++,
            onOpenPlace: (_) {},
            onOpenLink: (_) {},
            onCallPhone: (_) {},
          ),
        ),
      ),
    );

    // Failed delete keeps the view open and shows the Errors sentence.
    await tester.tap(find.byKey(const ValueKey('event_details_delete')));
    await tester.pumpAndSettle();
    expect(find.text('Delete Recital?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('delete_event_confirm')));
    await tester.pumpAndSettle();
    expect(
      find.text(
        Errors.message(const ApiException(500, ''), 'delete the event'),
      ),
      findsOneWidget,
    );
    expect(closed, 0);

    // Successful delete closes the view.
    shouldFail = false;
    await tester.tap(find.byKey(const ValueKey('event_details_delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delete_event_confirm')));
    await tester.pumpAndSettle();
    expect(deletedId, 7);
    expect(closed, 1);
  });

  testWidgets('shows past-event photos strip once loaded (#4830)', (
    tester,
  ) async {
    final photos = span(10);
    addTearDown(photos.dispose);
    var seeAll = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: CalendarEventDetailsHost(
            event: storedEvent,
            occurrence: occurrence,
            today: today,
            photos: photos,
            onSeeAllPhotos: () => seeAll++,
            delete: (_) async {},
            onEdit: () {},
            onCopy: () {},
            onClose: () {},
            onOpenPlace: (_) {},
            onOpenLink: (_) {},
            onCallPhone: (_) {},
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('calendar_event_photos')), findsNothing);
    await photos.load();
    await tester.pump();
    expect(find.byKey(const ValueKey('calendar_event_photos')), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('calendar_event_photos_see_all')),
    );
    expect(seeAll, 1);
  });

  for (final (label, size) in [
    ('narrow', const Size(360, 640)),
    ('wide', const Size(1280, 800)),
  ]) {
    testWidgets(
      '$label: launches place/link/phone externally and closes on Escape',
      (tester) async {
        setViewport(tester, size);
        final launched = <Uri>[];
        final calendar = CalendarController(
          listEvents: (_, _) async => [storedEvent],
          listPeople: () async => const [],
          canListPeople: () => false,
          syncAlerts: () async {},
          clock: () => today,
        );
        addTearDown(calendar.dispose);

        CalendarEventDetailsAction? result = CalendarEventDetailsAction.edit;
        await tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    key: const ValueKey('open_details'),
                    onPressed: () async {
                      result = await showCalendarEventDetails(
                        context,
                        calendar: calendar,
                        event: storedEvent,
                        occurrence: occurrence,
                        photosBetween: (from, to) => span(0),
                        launchExternal: (uri) async {
                          launched.add(uri);
                          // Exercise Android geo: fallback to web maps search.
                          return uri.scheme != 'geo';
                        },
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open_details')));
        await tester.pumpAndSettle();
        expect(find.byType(CalendarEventDetails), findsOneWidget);
        if (label == 'narrow') {
          expect(find.byType(BottomSheet), findsOneWidget);
        } else {
          expect(find.byType(Dialog), findsOneWidget);
        }

        await tester.tap(find.byKey(const ValueKey('event_details_place')));
        await tester.pump();
        await tester.tapOnText(
          find.textRange.ofSubstring('https://tickets.example.com'),
        );
        await tester.pump();
        await tester.tapOnText(find.textRange.ofSubstring('(555) 234-5678'));
        await tester.pump();

        expect(
          launched.any(
            (u) =>
                u.queryParameters['query'] == 'Civic Auditorium' ||
                u.queryParameters['q'] == 'Civic Auditorium',
          ),
          isTrue,
        );
        expect(launched, contains(Uri.parse('https://tickets.example.com')));
        expect(launched, contains(Uri.parse('tel:5552345678')));

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(CalendarEventDetails), findsNothing);
        expect(result, isNull);
      },
    );
  }
}
