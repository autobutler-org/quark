import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/utils/calendar_recurrence.dart';

/// Serialization, reminder rules, and recurrence expansion for private
/// calendar events (#4840).
void main() {
  test('CalendarEvent round-trips private through JSON, draft, and items', () {
    final event = CalendarEvent.fromJson({
      'id': 42,
      'calendarId': 1,
      'title': 'Surprise party',
      'start': '2026-10-01T16:00:00Z',
      'end': '2026-10-01T17:00:00Z',
      'owner': 'ada',
      'mine': true,
      'forMe': true,
      'private': true,
      'people': ['ada'],
    });
    expect(event.isPrivate, isTrue);

    final draft = event.toDraft();
    expect(draft.isPrivate, isTrue);
    expect(CalendarEvent.requestBody(draft)['private'], isTrue);
    expect(
      CalendarEvent.requestBody(draft.copyWith(isPrivate: false))['private'],
      isFalse,
    );

    final moved = event.movedTo(
      DateTime(2026, 10, 2, 16),
      DateTime(2026, 10, 2, 17),
    );
    expect(moved.isPrivate, isTrue);
    expect(event.copyWith().isPrivate, isTrue);

    final items = expandOccurrences(
      [event],
      DateTime(2026, 10, 1),
      DateTime(2026, 10, 2),
    );
    expect(items, hasLength(1));
    expect(items.single.isPrivate, isTrue);
  });

  test('private events remind only their owner even with everyone=true', () {
    final event = CalendarEvent(
      id: 42,
      title: 'Doctor',
      start: DateTime.utc(2026, 10, 1, 16),
      end: DateTime.utc(2026, 10, 1, 17),
      owner: 'ada',
      mine: true,
      isPrivate: true,
    );
    expect(event.remindsAccount('ada'), isTrue);
    expect(event.remindsAccount('sam'), isFalse);
    expect(event.remindsAccount('sam', everyone: true), isFalse);
    expect(event.remindsAccount('', everyone: true), isFalse);
  });
}
