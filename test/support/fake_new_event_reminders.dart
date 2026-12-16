import 'package:quark/controllers/new_event_reminders_controller.dart';

/// A [NewEventRemindersController] for an account that saved [settings]
/// (none by default, so the defaults), so a calendar test never reaches for
/// a Quark (#4850).
NewEventRemindersController fakeNewEventReminders([
  Map<String, dynamic> settings = const {},
]) => NewEventRemindersController(loadMySettings: () async => settings);
