import 'package:material_ui/material_ui.dart';

import '../../models/calendar_event_item.dart';
import '../../models/calendar_holiday_item.dart';
import '../../theme/quark_tokens.dart';
import '../calendar_holiday_chip.dart';
import '../calendar_labels.dart';

/// What `CalendarAgendaList` shows for a week with no events (#4860):
/// "Nothing this week", and when a later event is known, a link to it,
/// "Next: Dentist, Tue Jan 12".
///
/// Key prefixes: `calendar_agenda_next` on the link; the list keys the notice
/// `calendar_agenda_empty_week`.
class AgendaEmptyWeek extends StatelessWidget {
  /// Creates the notice, naming [next] when it is set and any [holidays] in
  /// the empty week.
  const AgendaEmptyWeek({
    this.next,
    this.onNextTap,
    this.holidays = const [],
    this.onHolidayTap,
    super.key,
  });

  /// The first event after the week, or null.
  final CalendarEventItem? next;

  /// Called by the link to [next]. Null leaves the link out.
  final VoidCallback? onNextTap;

  /// Public holidays falling in this empty week, shown quietly without
  /// hiding "Nothing this week" or [next] (#4887).
  final List<CalendarHolidayItem> holidays;

  /// Called when a holiday banner in this empty week is tapped.
  final ValueChanged<CalendarHolidayItem>? onHolidayTap;

  /// The link's words for [next]: "Next: Dentist, Tue Jan 12".
  static String nextLabel(CalendarEventItem next) =>
      'Next: ${next.title}, ${CalendarLabels.dayShort(next.start)}';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final next = this.next;
    final onHolidayTap = this.onHolidayTap;
    final holidaySummary = holidays
        .map(
          (h) => '${CalendarLabels.weekdayShort(h.date.weekday)} · ${h.title}',
        )
        .join(', ');
    return Padding(
      padding: EdgeInsets.all(tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: tokens.spacingXs,
        children: [
          Text(
            'Nothing this week',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w500,
              color: tokens.foreground,
            ),
          ),
          if (holidays.isNotEmpty) ...[
            Text(
              'Holidays this week: $holidaySummary',
              key: const ValueKey('calendar_agenda_empty_week_holidays'),
              style: TextStyle(fontSize: 13, color: tokens.holidayForeground),
            ),
            for (final holiday in holidays)
              CalendarHolidayChip(
                holiday: holiday,
                onTap: onHolidayTap == null
                    ? null
                    : () => onHolidayTap(holiday),
              ),
          ],
          if (next != null && onNextTap != null)
            TextButton(
              key: const ValueKey('calendar_agenda_next'),
              onPressed: onNextTap,
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                alignment: Alignment.centerLeft,
              ),
              child: Text(
                nextLabel(next),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ),
    );
  }
}
