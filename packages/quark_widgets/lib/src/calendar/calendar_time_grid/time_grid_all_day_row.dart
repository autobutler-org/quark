import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/calendar_event_item.dart';
import '../../models/calendar_holiday_item.dart';
import '../../theme/quark_tokens.dart';
import '../calendar_dates.dart';
import '../calendar_event_chip.dart';
import '../calendar_holiday_chip.dart';
import '../calendar_labels.dart';
import '../calendar_month_grid.dart';

/// The all-day row above `CalendarTimeGrid`'s timeline, one cell per date.
///
/// It keeps its height with nothing in it, so the timeline below never jumps
/// when an all-day event comes or goes. A single day says so when it has none.
/// A cell shows up to [maxPerDay] events and a "+N" line for the rest, which
/// opens that day. On a touch platform (see [wantsTouchTargets]) each chip
/// and the "+N" line is a 48dp-tall target, so the row is taller there
/// (#2939).
///
/// Key prefixes: `calendar_all_day_more_<yyyy-mm-dd>` on a cell's overflow
/// line, and each chip's own `calendar_event_` key.
class TimeGridAllDayRow extends StatelessWidget {
  /// Creates the row for [days].
  const TimeGridAllDayRow({
    required this.days,
    required this.events,
    this.holidays = const [],
    required this.gutterWidth,
    required this.narrow,
    this.snug = false,
    this.maxPerDay = 2,
    this.onEventTap,
    this.onHolidayTap,
    this.onMoreTap,
    super.key,
  });

  /// The dates on show, one cell each.
  final List<DateTime> days;

  /// Occurrences to place; only the all-day ones are shown.
  final List<CalendarEventItem> events;

  /// Read-only public holidays shown quietly above all-day events (#4887).
  final List<CalendarHolidayItem> holidays;

  /// The width of the hour gutter to its left, which holds the row's label.
  final double gutterWidth;

  /// Whether the cells are narrow week columns on a phone.
  final bool narrow;

  /// Whether a cell is only just a touch target wide, and the gutter beside
  /// the row narrow to match: chips take the whole cell, and the label two
  /// lines.
  final bool snug;

  /// The most events a cell lists before its "+N" line.
  final int maxPerDay;

  /// Called with the event whose chip was tapped.
  final ValueChanged<CalendarEventItem>? onEventTap;

  /// Called with the holiday whose chip was tapped.
  final ValueChanged<CalendarHolidayItem>? onHolidayTap;

  /// Called with the date whose "+N" line was tapped.
  final ValueChanged<DateTime>? onMoreTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final byDay = eventsByDay(events.where((e) => e.allDay));
    final byHolidayDay = holidaysByDay(holidays);
    final muted = TextStyle(fontSize: 11, color: tokens.secondaryForeground);
    final touch = wantsTouchTargets(context);

    return Container(
      constraints: const BoxConstraints(minHeight: 44),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: gutterWidth,
              child: Padding(
                padding: EdgeInsets.only(
                  right: snug ? tokens.spacingXs : tokens.spacingSm,
                ),
                child: Align(
                  alignment: Alignment.centerRight,
                  // Scaled down rather than clipped when large text outgrows
                  // the gutter.
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      snug ? 'All\nday' : 'All day',
                      textAlign: TextAlign.right,
                      semanticsLabel: 'All day',
                      style: muted,
                    ),
                  ),
                ),
              ),
            ),
            for (final (index, day) in days.indexed)
              Expanded(
                child: Container(
                  // In front, because a background border would inset the
                  // chips by its width and leave them short of the column.
                  foregroundDecoration: BoxDecoration(
                    border: index == 0
                        ? const Border()
                        : Border(left: BorderSide(color: tokens.border)),
                  ),
                  padding: EdgeInsets.symmetric(
                    horizontal: snug
                        ? 0
                        : narrow
                        ? 1
                        : 4,
                    vertical: 6,
                  ),
                  alignment: Alignment.centerLeft,
                  child: switch ((
                    byHolidayDay[CalendarDates.key(day)] ??
                        const <CalendarHolidayItem>[],
                    byDay[CalendarDates.key(day)] ??
                        const <CalendarEventItem>[],
                  )) {
                    (final dayHolidays, final dayEvents)
                        when dayHolidays.isEmpty && dayEvents.isEmpty =>
                      days.length == 1
                          ? Padding(
                              padding: const EdgeInsets.only(left: 6),
                              child: Text(
                                'No all-day events',
                                style: muted.copyWith(fontSize: 13),
                              ),
                            )
                          : const SizedBox.shrink(),
                    (final dayHolidays, final dayEvents) => Builder(
                      builder: (context) {
                        final total = dayHolidays.length + dayEvents.length;
                        final visibleSlots = total > maxPerDay
                            ? maxPerDay - 1
                            : maxPerDay;
                        final shownHolidays = math.min(
                          dayHolidays.length,
                          visibleSlots,
                        );
                        final shownEvents = math.max(
                          0,
                          visibleSlots - shownHolidays,
                        );
                        final remaining = total - shownHolidays - shownEvents;
                        return Column(
                          spacing: 2,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final holiday in dayHolidays.take(
                              shownHolidays,
                            ))
                              CalendarHolidayChip(
                                holiday: holiday,
                                dense: narrow,
                                onTap: onHolidayTap == null
                                    ? null
                                    : () => onHolidayTap!(holiday),
                              ),
                            for (final item in dayEvents.take(shownEvents))
                              CalendarEventChip(
                                item: item,
                                dense: narrow,
                                onTap: onEventTap == null
                                    ? null
                                    : () => onEventTap!(item),
                              ),
                            if (remaining > 0)
                              Semantics(
                                button: onMoreTap != null,
                                label:
                                    '$remaining more, '
                                    'show ${CalendarLabels.dayTitle(day)}',
                                excludeSemantics: true,
                                // Excluding the child's semantics drops its tap
                                // too, so the node carries its own (#2603).
                                onTap: onMoreTap == null
                                    ? null
                                    : () => onMoreTap!(day),
                                child: InkWell(
                                  mouseCursor: WidgetStateMouseCursor.clickable,
                                  key: ValueKey(
                                    'calendar_all_day_more_${CalendarDates.key(day)}',
                                  ),
                                  onTap: onMoreTap == null
                                      ? null
                                      : () => onMoreTap!(day),
                                  child: Container(
                                    constraints: BoxConstraints(
                                      minHeight: touch
                                          ? kMinInteractiveDimension
                                          : 0,
                                    ),
                                    alignment: Alignment.centerLeft,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                      vertical: 1,
                                    ),
                                    child: Text(
                                      '+$remaining',
                                      style: muted.copyWith(
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
