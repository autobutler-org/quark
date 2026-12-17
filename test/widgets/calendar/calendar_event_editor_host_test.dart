import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_editor_controller.dart';
import 'package:quark/controllers/taken_span_controller.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/widgets/calendar/calendar_event_editor_host.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The event form host: photos (#4830) and repeating-event scope dialogs on
/// save and delete (#4818).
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
    TakenSpanController? photos, {
    CalendarEditorController? editor,
    VoidCallback? onSeeAll,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
      home: Scaffold(
        body: CalendarEventEditorHost(
          editor:
              editor ??
              CalendarEditorController(
                draft: CalendarEventDraft(
                  title: 'Recital',
                  start: start,
                  end: end,
                ),
                eventId: 7,
                save: (draft, {id, scope}) async {},
                delete: (id, {scope}) async {},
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

  group('repeating event scope dialogs (#4818)', () {
    final weekly = CalendarEventDraft(
      title: 'Soccer practice',
      start: start,
      end: end,
      repeat: CalendarRepeat.weekly,
    );

    testWidgets('deleting a one-off keeps the confirmation dialog', (
      tester,
    ) async {
      final deleted = <(int, CalendarSeriesScope?)>[];
      final editor = CalendarEditorController(
        draft: CalendarEventDraft(title: 'Dentist', start: start, end: end),
        eventId: 7,
        save: (draft, {id, scope}) async {},
        delete: (id, {scope}) async => deleted.add((id, scope)),
      );
      addTearDown(editor.dispose);
      await pump(tester, null, editor: editor);

      await tester.tap(find.byKey(const ValueKey('event_delete')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('delete_event_confirm')),
        findsOneWidget,
      );
      expect(find.byType(CalendarSeriesScopeDialog), findsNothing);
      await tester.tap(find.byKey(const ValueKey('delete_event_confirm')));
      await tester.pumpAndSettle();
      expect(deleted, [(7, null)]);
    });

    testWidgets('deleting a repeating event asks which occurrences', (
      tester,
    ) async {
      final deleted = <(int, CalendarSeriesScope?)>[];
      final editor = CalendarEditorController(
        draft: weekly,
        eventId: 7,
        save: (draft, {id, scope}) async {},
        delete: (id, {scope}) async => deleted.add((id, scope)),
      );
      addTearDown(editor.dispose);
      await pump(tester, null, editor: editor);

      await tester.tap(find.byKey(const ValueKey('event_delete')));
      await tester.pumpAndSettle();
      expect(find.text('Delete Soccer practice?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('calendar_delete_cancel')));
      await tester.pumpAndSettle();
      expect(deleted, isEmpty);

      await tester.tap(find.byKey(const ValueKey('event_delete')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('calendar_delete_this')));
      await tester.pumpAndSettle();
      expect(deleted, [(7, CalendarSeriesScope.one)]);
    });

    testWidgets('saving a time-only change focuses "This event"', (
      tester,
    ) async {
      final saved = <CalendarSeriesScope?>[];
      final editor = CalendarEditorController(
        draft: weekly,
        eventId: 7,
        save: (draft, {id, scope}) async => saved.add(scope),
        delete: (id, {scope}) async {},
      );
      addTearDown(editor.dispose);
      await pump(tester, null, editor: editor);

      editor.update(weekly.withStartTime(16, 0));
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('event_save')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('calendar_edit_this')),
            )
            .autofocus,
        isTrue,
      );
      await tester.tap(find.byKey(const ValueKey('calendar_edit_this')));
      await tester.pumpAndSettle();
      expect(saved, [CalendarSeriesScope.one]);
    });

    testWidgets('saving a repeat-rule change offers only following and all', (
      tester,
    ) async {
      final saved = <CalendarSeriesScope?>[];
      final editor = CalendarEditorController(
        draft: weekly,
        eventId: 7,
        save: (draft, {id, scope}) async => saved.add(scope),
        delete: (id, {scope}) async {},
      );
      addTearDown(editor.dispose);
      await pump(tester, null, editor: editor);

      editor.update(weekly.copyWith(repeat: CalendarRepeat.daily));
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('event_save')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('calendar_edit_this')), findsNothing);
      expect(
        find.byKey(const ValueKey('calendar_edit_following')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('calendar_edit_all')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('calendar_edit_all')));
      await tester.pumpAndSettle();
      expect(saved, [CalendarSeriesScope.all]);
    });
  });
}
