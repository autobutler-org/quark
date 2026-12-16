import 'package:flutter/foundation.dart';

/// The reminder a new calendar event starts with (#4850): `newEventReminders`
/// in the account's own settings, one for a timed event and one for an
/// all-day event.
///
/// Each counts back from the event's start in minutes, as an event's own
/// reminder does, and null is none. An account that never chose gets
/// [defaults]: an hour before a timed event, nothing for an all-day one.
@immutable
class NewEventReminders {
  /// Creates the choice.
  const NewEventReminders({this.timed, this.allDay});

  /// The choice in [settings], the account's settings as the Quark sends
  /// them, or [defaults] when it holds none.
  factory NewEventReminders.fromSettings(Map<String, dynamic> settings) {
    final json = settings[settingsKey];
    if (json is! Map) return defaults;
    return NewEventReminders(
      timed: json['timed'] as int?,
      allDay: json['allDay'] as int?,
    );
  }

  /// What an account that never chose gets.
  static const NewEventReminders defaults = NewEventReminders(timed: 60);

  /// The key in the account's settings.
  static const String settingsKey = 'newEventReminders';

  /// The reminder of a new timed event, or null for none.
  final int? timed;

  /// The reminder of a new all-day event, or null for none.
  final int? allDay;

  /// The choice as `newEventReminders` holds it. Both fields are always
  /// sent, so null says none rather than never chosen.
  Map<String, dynamic> toJson() => {'timed': timed, 'allDay': allDay};

  @override
  bool operator ==(Object other) =>
      other is NewEventReminders &&
      other.timed == timed &&
      other.allDay == allDay;

  @override
  int get hashCode => Object.hash(timed, allDay);
}
