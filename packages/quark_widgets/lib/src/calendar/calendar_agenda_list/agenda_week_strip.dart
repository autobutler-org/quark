import 'package:material_ui/material_ui.dart';

import '../../models/calendar_day_events.dart';
import '../../theme/quark_tokens.dart';
import '../calendar_dates.dart';
import 'agenda_strip_day.dart';

/// The row of dates over `CalendarAgendaList`, one [AgendaStripDay] each.
///
/// A tap on a date calls [onDayTap] with it; the list scrolls to its heading.
///
/// Key prefixes: `calendar_strip_<dateKey>` on each date.
class AgendaWeekStrip extends StatelessWidget {
  /// Creates the strip for [days], marking [today].
  const AgendaWeekStrip({
    required this.days,
    required this.today,
    required this.onDayTap,
    super.key,
  });

  /// The dates to show, in order, with their events.
  final List<CalendarDayEvents> days;

  /// Today's date, drawn filled.
  final DateTime today;

  /// Called with the date tapped.
  final ValueChanged<DateTime> onDayTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingSm,
        vertical: tokens.spacingXs,
      ),
      child: Row(
        children: [
          for (final group in days)
            Expanded(
              child: AgendaStripDay(
                key: ValueKey('calendar_strip_${CalendarDates.key(group.day)}'),
                day: group.day,
                eventCount: group.events.length,
                isToday: CalendarDates.isSameDay(group.day, today),
                onTap: () => onDayTap(group.day),
              ),
            ),
        ],
      ),
    );
  }
}
