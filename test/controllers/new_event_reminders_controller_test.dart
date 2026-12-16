import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/new_event_reminders_controller.dart';
import 'package:quark/models/new_event_reminders.dart';

/// The reminder a new calendar event starts with, kept in the account's
/// settings (#4850).
void main() {
  test('an account that never chose gets an hour and none', () async {
    final c = NewEventRemindersController(
      loadMySettings: () async => {'themeColor': ''},
    );
    expect(c.value, NewEventReminders.defaults);
    await c.load();
    expect(c.hasLoaded, isTrue);
    expect(c.value, const NewEventReminders(timed: 60));
  });

  test('reads the account choice, none included', () async {
    final c = NewEventRemindersController(
      loadMySettings: () async => {
        'newEventReminders': {'timed': null, 'allDay': -540},
      },
    );
    await c.load();
    expect(c.value, const NewEventReminders(allDay: -540));
  });

  test('a failed load keeps the defaults and says so', () async {
    final c = NewEventRemindersController(
      loadMySettings: () async => throw Exception('offline'),
    );
    await c.load();
    expect(c.hasLoaded, isFalse);
    expect(c.value, NewEventReminders.defaults);
    expect(c.error, isNotNull);
  });

  test('a pick saves both kinds and keeps the other settings', () async {
    Map<String, dynamic> stored = {'themeColor': 'teal'};
    final c = NewEventRemindersController(
      loadMySettings: () async => stored,
      updateMySettings: (change) async => stored = change(stored),
    );
    await c.load();

    await c.setAllDay(-540);
    expect(stored, {
      'themeColor': 'teal',
      'newEventReminders': {'timed': 60, 'allDay': -540},
    });

    await c.setTimed(null);
    expect(stored['newEventReminders'], {'timed': null, 'allDay': -540});
    expect(c.value, const NewEventReminders(allDay: -540));
    expect(c.isSaving, isFalse);
  });

  test('a failed save puts the choice back', () async {
    final c = NewEventRemindersController(
      loadMySettings: () async => const {},
      updateMySettings: (_) async => throw Exception('offline'),
    );
    await c.load();
    await c.setTimed(15);
    expect(c.value, NewEventReminders.defaults);
    expect(c.error, isNotNull);
  });
}
