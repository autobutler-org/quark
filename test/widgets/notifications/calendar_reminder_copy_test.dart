import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/widgets/notifications/notification_copy.dart';

/// #4843: the words for a calendar reminder in the bell, written as the
/// Calendar page's reminder bar words it.
void main() {
  final now = DateTime(2026, 3, 8, 9);
  const localizations = DefaultMaterialLocalizations();

  AppNotification reminder(
    String title,
    DateTime startsAt, {
    bool allDay = false,
  }) => AppNotification(
    type: NotificationType.calendarReminder,
    link: '/calendar?date=2026-03-08',
    eventId: 1,
    eventTitle: title,
    startsAt: startsAt,
    allDay: allDay,
  );

  test('a timed event counts down to its start', () {
    final dentist = reminder('Dentist', DateTime(2026, 3, 8, 9, 15));
    expect(dentist.headline(now), 'Dentist · starts in 15 min');
    expect(
      dentist.headline(DateTime(2026, 3, 8, 9, 14, 30)),
      'Dentist · starting now',
    );
    expect(dentist.body(localizations), 'Sun, Mar 8 at 9:15 AM');
  });

  test('an all-day event says its day', () {
    final recital = reminder(
      "Ada's recital",
      DateTime(2026, 3, 8),
      allDay: true,
    );
    expect(recital.headline(now), "Ada's recital · today");
    expect(recital.body(localizations), 'All day, Sun, Mar 8');
    expect(
      reminder('Trip', DateTime(2026, 3, 9), allDay: true).headline(now),
      'Trip · tomorrow',
    );
    expect(
      reminder('Trip', DateTime(2026, 3, 10), allDay: true).headline(now),
      'Trip · Tue, Mar 10',
    );
  });

  test('an untitled event still reads', () {
    expect(
      reminder('  ', DateTime(2026, 3, 8, 10)).headline(now),
      'Calendar reminder · starts in 1 h',
    );
  });

  test('has its own switch in Settings', () {
    expect(NotificationType.calendarReminder.adminOnly, isFalse);
    expect(
      NotificationType.calendarReminder.settingTitle,
      'Calendar reminders',
    );
  });
}
