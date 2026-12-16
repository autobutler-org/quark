import 'package:material_ui/material_ui.dart';

import '../calendar/calendar_labels.dart';
import '../layout/quark_section.dart';
import '../core/quark_dropdown_field.dart';
import '../theme/quark_tokens.dart';

/// The Settings section choosing the reminder a new calendar event starts
/// with: one dropdown for timed events (None, At start, 15 min, 1 hour or
/// 1 day before) and one for all-day events (None, or 9 AM on the day).
///
/// The values are the caller's, minutes before the start or null for none,
/// as an event's own reminder counts them. A value not among the choices,
/// set elsewhere, shows as a choice of its own rather than being dropped. A
/// null callback disables its dropdown, as while the values load.
///
/// Keys: `settings_new_event_reminder_timed` and
/// `settings_new_event_reminder_all_day` on the two dropdowns.
///
/// ```dart
/// NewEventReminderSetting(
///   timed: reminders.timed,
///   allDay: reminders.allDay,
///   onTimedChanged: reminders.setTimed,
///   onAllDayChanged: reminders.setAllDay,
/// )
/// ```
class NewEventReminderSetting extends StatelessWidget {
  /// Creates the section showing [timed] and [allDay].
  const NewEventReminderSetting({
    required this.timed,
    required this.allDay,
    this.onTimedChanged,
    this.onAllDayChanged,
    super.key,
  });

  /// The reminder a new timed event starts with, or null for none.
  final int? timed;

  /// The reminder a new all-day event starts with, or null for none. It
  /// counts back from the event's midnight, so -540 is 9 AM on the day.
  final int? allDay;

  /// Called with the timed reminder picked, null for none. Null disables the
  /// dropdown.
  final ValueChanged<int?>? onTimedChanged;

  /// Called with the all-day reminder picked, null for none. Null disables
  /// the dropdown.
  final ValueChanged<int?>? onAllDayChanged;

  /// The reminders a timed event offers, in minutes before the start.
  static const List<int> timedChoices = [0, 15, 60, 24 * 60];

  /// The reminders an all-day event offers: 9 AM on the day.
  static const List<int> allDayChoices = [-9 * 60];

  /// The dropdowns' value for no reminder. They hold strings, since a null
  /// value would read as nothing chosen.
  static const String _none = 'none';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);

    Widget dropdown({
      required Key key,
      required String label,
      required int? value,
      required List<int> choices,
      required bool allDay,
      required ValueChanged<int?>? onChanged,
    }) => QuarkDropdownField<String>(
      key: key,
      labelText: label,
      initialValue: value?.toString() ?? _none,
      items: [
        const DropdownMenuItem(value: _none, child: Text('None')),
        for (final minutes in [
          ...choices,
          if (value != null && !choices.contains(value)) value,
        ])
          DropdownMenuItem(
            value: '$minutes',
            child: Text(
              CalendarLabels.reminder(
                minutes,
                allDay: allDay,
                use24Hour: use24Hour,
              ),
            ),
          ),
      ],
      onChanged: onChanged == null
          ? null
          : (picked) {
              if (picked == null) return;
              onChanged(int.tryParse(picked));
            },
    );

    return QuarkSection(
      title: 'Remind me before new events',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacingSm,
        children: [
          dropdown(
            key: const ValueKey('settings_new_event_reminder_timed'),
            label: 'Events with a time',
            value: timed,
            choices: timedChoices,
            allDay: false,
            onChanged: onTimedChanged,
          ),
          dropdown(
            key: const ValueKey('settings_new_event_reminder_all_day'),
            label: 'All-day events',
            value: allDay,
            choices: allDayChoices,
            allDay: true,
            onChanged: onAllDayChanged,
          ),
        ],
      ),
    );
  }
}
