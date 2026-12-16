import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import '../calendar_dates.dart';
import '../calendar_labels.dart';

/// A date's heading in `CalendarUpcomingList`. Within the coming week it is
/// "Today", "Tomorrow" or the weekday, then the date; after that the date,
/// then how far off it is: "Tue, Jan 12 · in 3 weeks" (#4860).
class UpcomingDayHeader extends StatelessWidget {
  /// Creates the heading for [day], worded relative to [today].
  const UpcomingDayHeader({required this.day, required this.today, super.key});

  /// The date the group holds.
  final DateTime day;

  /// Today's date.
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final String name;
    final String date;
    if (CalendarDates.isSameDay(day, today)) {
      name = 'Today';
      date = CalendarLabels.dayTitle(day);
    } else if (CalendarDates.isSameDay(
      day,
      CalendarDates.addDays(CalendarDates.dateOnly(today), 1),
    )) {
      name = 'Tomorrow';
      date = CalendarLabels.dayTitle(day);
    } else if (CalendarDates.dateOnly(
      day,
    ).isBefore(CalendarDates.addDays(CalendarDates.dateOnly(today), 7))) {
      name = CalendarLabels.weekday(day.weekday);
      date = '${CalendarLabels.month(day.month)} ${day.day}';
    } else {
      name = CalendarLabels.dayTitleShort(day);
      date = CalendarLabels.distance(day, today);
    }
    return Semantics(
      header: true,
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: name,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: tokens.foreground,
              ),
            ),
            TextSpan(text: ' · $date'),
          ],
        ),
        style: TextStyle(fontSize: 13, color: tokens.secondaryForeground),
      ),
    );
  }
}
