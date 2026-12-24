import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../layout/quark_app_bar.dart';
import '../models/calendar_event_item.dart';
import '../models/calendar_holiday_item.dart';
import '../theme/quark_tokens.dart';
import 'calendar_dates.dart';
import 'calendar_month_grid.dart';
import 'calendar_month_view/month_day_list.dart';

/// The calendar's Month view: a [CalendarMonthGrid], and on a phone the
/// selected date's events listed under it (#4862).
///
/// At or above [QuarkAppBar.compactBreakpoint] wide it is the grid alone,
/// filling the height it is given: tapping a date opens it with [onDayOpen].
/// The grid marks [selectedDay] there only when it is [today], as it always
/// has.
///
/// Narrower, on a phone, the grid shrinks to [phoneRowHeight] a week, never
/// more than [maxGridShare] of the height, and under it [selectedDay]'s
/// events are listed the way the List view draws them: time, a bar in the
/// event's color, the title on one line, and the place. Tapping another date
/// calls [onDaySelected] and the month stays on screen; tapping the selected
/// date again, or the list's heading, calls [onDayOpen]. A date with nothing
/// on it says "Nothing on this day" with an "Add an event" that calls
/// [onAddOn] with that date. The dots stay the grid's marker: the list is
/// where their titles are read.
///
/// A long press on a date calls [onDayLongPress] at every width, and the hover
/// add button calls [onAddTap]. Give it a bounded height, as the grid needs.
///
/// Key prefixes: the grid's (`calendar_day_<dateKey>` and the rest),
/// `calendar_month_day_heading` on the list's heading,
/// `calendar_month_day_event_<item.key>` on each listed event,
/// `calendar_month_day_empty_<dateKey>` on an empty date's notice, and
/// `calendar_month_day_add` on its button.
///
/// ```dart
/// CalendarMonthView(
///   selectedDay: controller.anchor,
///   today: controller.today,
///   events: controller.occurrences,
///   onDaySelected: (day) => select(day),
///   onDayOpen: (day) => showDay(day),
///   onEventTap: (item) => edit(item.eventId),
/// );
/// ```
class CalendarMonthView extends StatelessWidget {
  /// Creates the Month view around [selectedDay].
  const CalendarMonthView({
    required this.selectedDay,
    required this.today,
    required this.events,
    this.holidays = const [],
    this.firstWeekday = CalendarDates.defaultFirstWeekday,
    this.isLoading = false,
    this.onDaySelected,
    this.onDayOpen,
    this.onDayLongPress,
    this.onAddTap,
    this.onEventTap,
    this.onHolidayTap,
    this.onAddEvent,
    this.onAddOn,
    super.key,
  });

  /// The selected date; its month is the one on show.
  final DateTime selectedDay;

  /// Today's date.
  final DateTime today;

  /// The occurrences on the grid, in any order.
  final List<CalendarEventItem> events;

  /// Read-only public holidays shown quietly on the grid and day list (#4887).
  final List<CalendarHolidayItem> holidays;

  /// The weekday each row starts on.
  final int firstWeekday;

  /// Whether [events] is still loading, which holds back the empty notices.
  final bool isLoading;

  /// Called on a phone with a date tapped other than [selectedDay].
  final ValueChanged<DateTime>? onDaySelected;

  /// Called with a date to open in the Day view.
  final ValueChanged<DateTime>? onDayOpen;

  /// Called with the date that was long-pressed.
  final ValueChanged<DateTime>? onDayLongPress;

  /// Called with the date whose hover add button was pressed.
  final ValueChanged<DateTime>? onAddTap;

  /// Called with the event that was tapped.
  final ValueChanged<CalendarEventItem>? onEventTap;

  /// Called with the holiday that was tapped.
  final ValueChanged<CalendarHolidayItem>? onHolidayTap;

  /// Called by a wide empty month's "Add an event".
  final VoidCallback? onAddEvent;

  /// Called on a phone by an empty date's "Add an event", with that date.
  final ValueChanged<DateTime>? onAddOn;

  /// A week's height on a phone: a finger's target, with room for the dots.
  static const double phoneRowHeight = 48;

  /// The weekday heading's height on a phone at the normal text size.
  static const double phoneHeadingHeight = 24;

  /// The most of the height a phone's grid takes, leaving the rest to the
  /// list.
  static const double maxGridShare = 0.6;

  @override
  Widget build(BuildContext context) {
    final onDayOpen = this.onDayOpen;
    final onDaySelected = this.onDaySelected;
    final onAddOn = this.onAddOn;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= QuarkAppBar.compactBreakpoint) {
          return CalendarMonthGrid(
            month: selectedDay,
            today: today,
            selectedDay: CalendarDates.isSameDay(selectedDay, today)
                ? today
                : null,
            events: events,
            holidays: holidays,
            firstWeekday: firstWeekday,
            isLoading: isLoading,
            onDayTap: onDayOpen,
            onDayLongPress: onDayLongPress,
            onAddTap: onAddTap,
            onEventTap: onEventTap,
            onHolidayTap: onHolidayTap,
            onAddEvent: onAddEvent,
          );
        }

        final rows =
            CalendarDates.monthGrid(
              selectedDay,
              firstWeekday: firstWeekday,
            ).length ~/
            7;
        final gridHeight = math.min(
          constraints.maxHeight * maxGridShare,
          rows * phoneRowHeight +
              MediaQuery.textScalerOf(context).scale(phoneHeadingHeight),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: gridHeight,
              child: CalendarMonthGrid(
                month: selectedDay,
                today: today,
                selectedDay: selectedDay,
                events: events,
                holidays: holidays,
                firstWeekday: firstWeekday,
                isLoading: isLoading,
                showEmptyNotice: false,
                onDayTap: (day) => CalendarDates.isSameDay(day, selectedDay)
                    ? onDayOpen?.call(day)
                    : onDaySelected?.call(day),
                onDayLongPress: onDayLongPress,
                onAddTap: onAddTap,
                onEventTap: onEventTap,
                onHolidayTap: onHolidayTap,
              ),
            ),
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(color: QuarkTokens.of(context).border),
                  ),
                ),
                child: MonthDayList(
                  day: selectedDay,
                  today: today,
                  events:
                      eventsByDay(events)[CalendarDates.key(selectedDay)] ??
                      const [],
                  holidays:
                      holidaysByDay(holidays)[CalendarDates.key(selectedDay)] ??
                      const [],
                  isLoading: isLoading,
                  onOpen: onDayOpen == null
                      ? null
                      : () => onDayOpen(selectedDay),
                  onEventTap: onEventTap,
                  onHolidayTap: onHolidayTap,
                  onAdd: onAddOn == null ? null : () => onAddOn(selectedDay),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
