import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/calendar_event_draft.dart';
import '../../models/calendar_event_kind.dart';
import '../../theme/quark_tokens.dart';
import '../calendar_phone_alerts.dart';
import '../calendar_reminders.dart';
import 'editor_field_row.dart';
import 'occasion_date_picker.dart';
import 'reminder_picker.dart';

/// The short form's fields for a birthday or anniversary (#4820): whose name,
/// month and day, "Year (optional)", and the reminder control (defaulting to
/// 9 AM on the day). Leaves out times, place, repeat, color and notes.
///
/// Key prefixes: `event_occasion_name`, `event_occasion_month`,
/// `event_occasion_day`, `event_occasion_year`, plus `ReminderPicker`'s keys.
class OccasionEventFields extends StatelessWidget {
  /// Creates the short form fields around [draft].
  const OccasionEventFields({
    required this.draft,
    required this.wide,
    required this.isNew,
    required this.nameController,
    required this.yearController,
    required this.phoneAlerts,
    required this.people,
    required this.onNameChanged,
    required this.onDateChanged,
    required this.onYearChanged,
    required this.onReminderChanged,
    this.onPickReminderTime,
    this.yearError,
    this.photos,
    this.me,
    super.key,
  });

  /// The birthday or anniversary draft being edited.
  final CalendarEventDraft draft;

  /// Whether labels sit beside their fields rather than above them.
  final bool wide;

  /// Whether this creates a new entry (focuses the name field).
  final bool isNew;

  /// Controller for the plain-text name field.
  final TextEditingController nameController;

  /// Controller for the optional four-digit year field.
  final TextEditingController yearController;

  /// Whether this device alerts for reminders.
  final CalendarPhoneAlerts phoneAlerts;

  /// Household usernames, used to word who else gets the reminder.
  final List<String> people;

  /// Signed-in username, left out of the reminder line.
  final String? me;

  /// Inline error sentence under the year field, or null.
  final String? yearError;

  /// Optional photo strip when editing a past occurrence.
  final Widget? photos;

  /// Called when the name text changes.
  final ValueChanged<String> onNameChanged;

  /// Called when the month or day dropdown changes.
  final void Function(int month, int day) onDateChanged;

  /// Called when the optional year text changes.
  final ValueChanged<String> onYearChanged;

  /// Called when the reminder chip changes.
  final ValueChanged<int?> onReminderChanged;

  /// Opens the time picker for an all-day reminder's time of day.
  final VoidCallback? onPickReminderTime;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final isBirthday = draft.kind == CalendarEventKind.birthday;
    final errorStyle = TextStyle(fontSize: 12, color: tokens.error);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: wide ? 10.0 : 14.0,
      children: [
        EditorFieldRow(
          label: 'Whose',
          icon: QuarkIcons.person_outline,
          wide: wide,
          child: Semantics(
            label: isBirthday ? 'Whose birthday' : 'Whose anniversary',
            child: TextField(
              key: const ValueKey('event_occasion_name'),
              controller: nameController,
              autofocus: isNew,
              keyboardType: TextInputType.name,
              textInputAction: TextInputAction.next,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                hintText: isBirthday ? 'e.g. Ada' : 'e.g. Sam and Lee',
                isDense: true,
              ),
              onChanged: onNameChanged,
            ),
          ),
        ),
        ?photos,
        EditorFieldRow(
          label: 'Date',
          icon: QuarkIcons.calendar_today_outlined,
          wide: wide,
          child: OccasionDatePicker(
            month: draft.start.month,
            day: draft.start.day,
            onChanged: onDateChanged,
          ),
        ),
        EditorFieldRow(
          label: 'Year (optional)',
          wide: wide,
          alignTop: yearError != null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [
              Semantics(
                label: 'Year (optional)',
                child: TextField(
                  key: const ValueKey('event_occasion_year'),
                  controller: yearController,
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(4),
                  ],
                  decoration: InputDecoration(
                    hintText: isBirthday ? 'e.g. 2018' : 'e.g. 1986',
                    isDense: true,
                  ),
                  onChanged: onYearChanged,
                ),
              ),
              if (yearError != null) Text(yearError!, style: errorStyle),
            ],
          ),
        ),
        EditorFieldRow(
          label: 'Remind me',
          icon: QuarkIcons.notifications_outlined,
          wide: wide,
          alignTop: true,
          child: ReminderPicker(
            value: draft.reminderMinutes,
            allDay: true,
            phoneAlerts: phoneAlerts,
            reminded: CalendarReminders.remindedLine(
              accounts: people,
              people: draft.people,
              household: draft.household,
              me: me,
            ),
            onPickTime: draft.reminderMinutes == null
                ? null
                : onPickReminderTime,
            onChanged: onReminderChanged,
          ),
        ),
      ],
    );
  }
}
