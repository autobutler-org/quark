import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/calendar_editor_controller.dart';
import 'package:quark/controllers/taken_span_controller.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/widgets/calendar/calendar_event_editor_host.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The event form's photos (#4830): the strip appears once the photos taken
/// during the event arrive, an event with none shows nothing, and See all
/// calls back.
void main() {
  final start = DateTime(2025, 6, 14, 15);
  final end = DateTime(2025, 6, 14, 17);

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

  Future<void> pump(
    WidgetTester tester,
    TakenSpanController photos, {
    VoidCallback? onSeeAll,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
      home: Scaffold(
        body: CalendarEventEditorHost(
          editor: CalendarEditorController(
            draft: CalendarEventDraft(title: 'Recital', start: start, end: end),
            eventId: 7,
            save: (draft, {id}) async {},
            delete: (id) async {},
          ),
          photos: photos,
          onSeeAllPhotos: onSeeAll,
        ),
      ),
    ),
  );

  testWidgets('shows the strip once the photos arrive', (tester) async {
    final photos = span(12);
    var seeAll = 0;
    await pump(tester, photos, onSeeAll: () => seeAll++);
    // The form is up before anything was asked.
    expect(find.text('Edit event'), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar_event_photos')), findsNothing);

    await photos.load();
    await tester.pump();
    expect(find.byKey(const ValueKey('calendar_event_photos')), findsOne);
    expect(find.text('See all 12'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('calendar_event_photos_see_all')),
    );
    expect(seeAll, 1);
  });

  testWidgets('an event with no photos shows nothing', (tester) async {
    final photos = span(0);
    await pump(tester, photos);
    await photos.load();
    await tester.pump();
    expect(find.byKey(const ValueKey('calendar_event_photos')), findsNothing);
    expect(find.text('Photos from this event'), findsNothing);
  });
}
