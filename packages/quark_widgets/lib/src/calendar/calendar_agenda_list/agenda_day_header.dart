import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import '../calendar_dates.dart';
import '../calendar_labels.dart';

/// A date's heading in `CalendarAgendaList`: "Today · Tue Nov 17",
/// "Tomorrow · Wed Nov 18", or just "Thu Nov 19".
///
/// Key prefixes: none of its own; the list keys it
/// `calendar_agenda_day_<dateKey>`.
class AgendaDayHeader extends StatelessWidget {
  /// Creates the heading for [day], worded relative to [today].
  const AgendaDayHeader({required this.day, required this.today, super.key});

  /// The date the group holds.
  final DateTime day;

  /// Today's date.
  final DateTime today;

  /// The heading's words for [day] seen from [today].
  static String label(DateTime day, DateTime today) {
    final date =
        '${CalendarLabels.weekdayShort(day.weekday)} '
        '${CalendarLabels.monthShort(day.month)} ${day.day}';
    if (CalendarDates.isSameDay(day, today)) return 'Today · $date';
    final tomorrow = CalendarDates.addDays(CalendarDates.dateOnly(today), 1);
    if (CalendarDates.isSameDay(day, tomorrow)) return 'Tomorrow · $date';
    return date;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final isToday = CalendarDates.isSameDay(day, today);
    return Semantics(
      header: true,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          tokens.spacingMd,
          tokens.spacingMd,
          tokens.spacingMd,
          tokens.spacingXs,
        ),
        child: Text(
          label(day, today),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: isToday ? tokens.primary : tokens.secondaryForeground,
          ),
        ),
      ),
    );
  }
}
