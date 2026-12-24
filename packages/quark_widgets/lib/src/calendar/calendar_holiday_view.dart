import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/calendar_holiday_item.dart';
import '../theme/quark_tokens.dart';
import 'calendar_followed_event_view/followed_event_detail_line.dart';
import 'calendar_labels.dart';

/// A calm read-only detail view for a public holiday or observance (#4887).
///
/// Shows the holiday's title, date, source and kind (such as
/// `"United States · Public holiday"`), an optional lunar moon-sighting note,
/// **Close**, and **Add an event on this day**. Holidays are reference facts,
/// so there is no Edit, Delete, or Copy action.
///
/// The caller places it in a bottom sheet on a phone or a dialog on a wider
/// screen; this widget does not close itself.
///
/// Key prefixes: `calendar_holiday_view_source`, `calendar_holiday_view_note`,
/// `calendar_holiday_view_add_event`, and `calendar_holiday_view_close`.
///
/// ```dart
/// CalendarHolidayView(
///   holiday: holiday,
///   onAddEvent: () => createEventOn(holiday.date),
///   onClose: () => Navigator.of(context).pop(),
/// );
/// ```
class CalendarHolidayView extends StatelessWidget {
  /// Creates the read-only detail view for [holiday].
  const CalendarHolidayView({
    required this.holiday,
    required this.onAddEvent,
    required this.onClose,
    super.key,
  });

  /// The holiday occurrence that was tapped.
  final CalendarHolidayItem holiday;

  /// Called when **Add an event on this day** is pressed.
  final VoidCallback onAddEvent;

  /// Called when **Close** is pressed.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final text = Theme.of(context).textTheme;
    return SingleChildScrollView(
      padding: EdgeInsets.all(tokens.spacingLg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              ExcludeSemantics(
                child: Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: tokens.holidaySurface,
                    border: Border.all(color: tokens.holidayBorder),
                    borderRadius: BorderRadius.circular(tokens.radiusSm),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    QuarkIcons.calendar_today_outlined,
                    size: 15,
                    color: tokens.holidayForeground,
                  ),
                ),
              ),
              SizedBox(width: tokens.spacingSm),
              Expanded(child: Text(holiday.title, style: text.titleLarge)),
            ],
          ),
          FollowedEventDetailLine(
            icon: QuarkIcons.calendar_month_outlined,
            text: CalendarLabels.dayTitle(holiday.date),
          ),
          SizedBox(height: tokens.spacingSm),
          Text(
            '${holiday.source} · ${holiday.kindLabel}',
            key: const ValueKey('calendar_holiday_view_source'),
            style: text.bodyMedium?.copyWith(color: tokens.secondaryForeground),
          ),
          if (holiday.lunarNote.isNotEmpty) ...[
            SizedBox(height: tokens.spacingSm),
            Text(
              holiday.lunarNote,
              key: const ValueKey('calendar_holiday_view_note'),
              style: text.bodySmall?.copyWith(color: tokens.mutedForeground),
            ),
          ],
          SizedBox(height: tokens.spacingLg),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              TextButton(
                key: const ValueKey('calendar_holiday_view_close'),
                onPressed: onClose,
                child: const Text('Close'),
              ),
              FilledButton(
                key: const ValueKey('calendar_holiday_view_add_event'),
                onPressed: onAddEvent,
                child: const Text('Add an event on this day'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
