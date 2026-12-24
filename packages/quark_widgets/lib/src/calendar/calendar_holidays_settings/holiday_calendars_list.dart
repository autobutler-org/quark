import 'package:material_ui/material_ui.dart';

import '../../models/calendar_holiday_calendar_option.dart';
import '../../settings/settings_row.dart';
import '../../theme/quark_tokens.dart';

/// Standalone **Religious and cultural calendars** switches inside
/// `CalendarHolidaysSettings` (#4887).
///
/// Admins can turn any opt-in calendar on or off for the household; non-admin
/// members see the active ones read-only. Calendars with a lunar moon-sighting
/// note display that quiet note beneath their title.
///
/// Key prefixes: `calendar_holidays_calendars_heading` and
/// `calendar_holidays_calendar_<id>`.
class HolidayCalendarsList extends StatelessWidget {
  /// Creates the standalone calendars section.
  const HolidayCalendarsList({
    required this.calendars,
    required this.selectedIds,
    required this.canEdit,
    required this.busy,
    this.onToggled,
    super.key,
  });

  /// All standalone religious and cultural calendars offered by the catalog.
  final List<CalendarHolidayCalendarOption> calendars;

  /// Currently enabled standalone calendar IDs for the household.
  final List<String> selectedIds;

  /// Whether the signed-in person is an admin who can change household
  /// calendars.
  final bool canEdit;

  /// Whether a save request is currently in flight.
  final bool busy;

  /// Called with `(calendarId, enabled)` when an admin toggles a calendar.
  final void Function(String calendarId, bool enabled)? onToggled;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final selectedSet = selectedIds.toSet();
    final visibleCalendars = canEdit
        ? calendars
        : [
            for (final cal in calendars)
              if (selectedSet.contains(cal.id)) cal,
          ];
    if (visibleCalendars.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: tokens.spacingMd),
        Divider(height: 1, color: tokens.border),
        SizedBox(height: tokens.spacingMd),
        Text(
          'Religious and cultural calendars',
          key: const ValueKey('calendar_holidays_calendars_heading'),
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: tokens.foreground,
          ),
        ),
        SizedBox(height: tokens.spacingXs),
        Text(
          canEdit
              ? 'Optional observance calendars shown quietly alongside public '
                    'holidays for everyone on this Quark.'
              : 'Set by an admin for everyone on this Quark.',
          style: TextStyle(fontSize: 13, color: tokens.secondaryForeground),
        ),
        SizedBox(height: tokens.spacingXs),
        for (final cal in visibleCalendars)
          if (canEdit)
            SettingsRow.toggle(
              key: ValueKey('calendar_holidays_calendar_${cal.id}'),
              title: Text(cal.name),
              subtitle: cal.lunarNote.isEmpty ? null : Text(cal.lunarNote),
              value: selectedSet.contains(cal.id),
              onChanged: busy || onToggled == null
                  ? null
                  : (on) => onToggled!(cal.id, on),
            )
          else
            Padding(
              key: ValueKey('calendar_holidays_calendar_${cal.id}'),
              padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    cal.name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: tokens.foreground,
                    ),
                  ),
                  if (cal.lunarNote.isNotEmpty)
                    Text(
                      cal.lunarNote,
                      style: TextStyle(
                        fontSize: 13,
                        color: tokens.mutedForeground,
                      ),
                    ),
                ],
              ),
            ),
      ],
    );
  }
}
