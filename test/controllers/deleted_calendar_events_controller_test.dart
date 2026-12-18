import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/deleted_calendar_events_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/deleted_calendar_event.dart';
import 'package:quark/utils/error_text.dart';

/// Tests for [DeletedCalendarEventsController] (#4828): loading, error state,
/// restoring an item, and notifying the calendar to refresh.
void main() {
  DeletedCalendarEvent sample(int id, String title) => DeletedCalendarEvent(
    event: CalendarEvent(
      id: id,
      title: title,
      start: DateTime.utc(2026, 10, 1, 15),
      end: DateTime.utc(2026, 10, 1, 16),
    ),
    deletedAt: DateTime.utc(2026, 10, 8, 12),
    deletedBy: 'sam',
  );

  test('load populates items and clears error', () async {
    final c = DeletedCalendarEventsController(
      listDeleted: () async => [sample(1, 'Dentist'), sample(2, 'Vet')],
      restoreEvent: (id) async => sample(id, 'Dentist').event,
    );
    await c.load();
    expect(c.isLoading, isFalse);
    expect(c.error, isNull);
    expect(c.items.map((e) => e.event.id), [1, 2]);
  });

  test('load records failure in error', () async {
    final c = DeletedCalendarEventsController(
      listDeleted: () async => throw const ApiException(500, 'load'),
      restoreEvent: (id) async => sample(id, 'Dentist').event,
    );
    await c.load();
    expect(c.isLoading, isFalse);
    expect(c.error, isA<ApiException>());
    expect(c.items, isEmpty);
  });

  test(
    'restore removes item, calls onRestored, and clears restoringIds',
    () async {
      final restoredIds = <int>[];
      final notifiedIds = <int>[];
      final c = DeletedCalendarEventsController(
        listDeleted: () async => [sample(1, 'Dentist'), sample(2, 'Vet')],
        restoreEvent: (id) async {
          restoredIds.add(id);
          return sample(id, 'Dentist').event;
        },
        onRestored: (id) async => notifiedIds.add(id),
      );
      await c.load();
      await c.restore(1);
      expect(restoredIds, [1]);
      expect(notifiedIds, [1]);
      expect(c.items.map((e) => e.event.id), [2]);
      expect(c.restoringIds, isEmpty);
    },
  );

  test('failed restore keeps item in list and clears restoringIds', () async {
    final c = DeletedCalendarEventsController(
      listDeleted: () async => [sample(1, 'Dentist')],
      restoreEvent: (_) async => throw const ApiException(500, 'restore'),
    );
    await c.load();
    await expectLater(c.restore(1), throwsA(isA<ApiException>()));
    expect(c.items.map((e) => e.event.id), [1]);
    expect(c.restoringIds, isEmpty);
  });
}
