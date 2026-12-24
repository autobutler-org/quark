import 'package:material_ui/material_ui.dart';

import '../models/calendar_day_events.dart';
import '../models/calendar_event_item.dart';
import '../models/calendar_holiday_item.dart';
import '../theme/quark_tokens.dart';
import '../theme/reduce_motion.dart';
import 'calendar_agenda_list/agenda_day_header.dart';
import 'calendar_agenda_list/agenda_empty_week.dart';
import 'calendar_agenda_list/agenda_event_row.dart';
import 'calendar_agenda_list/agenda_week_strip.dart';
import 'calendar_agenda_list/holiday_agenda_toggle.dart';
import 'calendar_dates.dart';
import 'calendar_holiday_chip.dart';

/// A week as a list by day under a strip of its dates: the calendar's List
/// view, and what a phone opens on (#4231).
///
/// The strip shows each date's weekday initial and number, a dot under a date
/// with events, and today filled; a tap on a date scrolls the list to it.
/// Below it every date of [days] gets a heading ("Today · Tue Nov 17") over
/// its events, each with its times, a bar in its color, its title on one line
/// and its location. A date with nothing on it says "No events", except while
/// [isLoading], when an empty date only means its events have not arrived.
///
/// A week with no events at all says "Nothing this week" instead (#4860),
/// and with [nextEvent] a link under it, "Next: Dentist, Tue Jan 12", that
/// calls [onNextEventTap] so the caller can go to that week.
///
/// When [canToggleHolidays] is true and [onShowHolidaysChanged] is supplied, a
/// compact **Show holidays** switch sits right beneath the week strip so the
/// signed-in person can hide or show holidays without leaving the agenda
/// (#4887).
///
/// The list opens scrolled to today when [days] holds it, and again whenever
/// [days] moves to another span; any other span opens at its first date. It
/// always scrolls, so a `RefreshIndicator` around it can pull to refresh.
/// Its foot leaves room for a floating + button.
///
/// Stepping to the next or previous week is the caller's: the strip and the
/// list are what a sideways swipe or the bar's arrows move.
///
/// Key prefixes: `calendar_strip_<dateKey>` on each date in the strip,
/// `calendar_agenda_show_holidays` on the holiday visibility toggle,
/// `calendar_agenda_day_<dateKey>` on each heading,
/// `calendar_agenda_empty_<dateKey>` on a date's "No events",
/// `calendar_agenda_<item.key>` on each event row, `calendar_agenda_empty_week`
/// on "Nothing this week" and `calendar_agenda_next` on its link.
///
/// ```dart
/// CalendarAgendaList(
///   days: controller.agenda,
///   today: controller.today,
///   isLoading: controller.isLoading,
///   onEventTap: (item) => edit(item.eventId),
/// );
/// ```
class CalendarAgendaList extends StatefulWidget {
  /// Creates the list of [days].
  const CalendarAgendaList({
    required this.days,
    required this.today,
    this.holidays = const [],
    this.canToggleHolidays = false,
    this.showHolidays = true,
    this.onShowHolidaysChanged,
    this.isLoading = false,
    this.onEventTap,
    this.onHolidayTap,
    this.nextEvent,
    this.onNextEventTap,
    super.key,
  });

  /// The dates to list, in order, each with its events in the order to show
  /// them. Usually one week.
  final List<CalendarDayEvents> days;

  /// Today's date, filled in the strip and named in its heading.
  final DateTime today;

  /// Read-only public holidays in this span (#4887). Never adds event dots to
  /// the strip and never suppresses "No events" or "Nothing this week".
  final List<CalendarHolidayItem> holidays;

  /// Whether the household has holidays enabled so the agenda offers a
  /// personal **Show holidays** toggle (#4887).
  final bool canToggleHolidays;

  /// Whether holidays are currently shown for the signed-in person.
  final bool showHolidays;

  /// Called when the user flips the agenda's **Show holidays** switch.
  final ValueChanged<bool>? onShowHolidaysChanged;

  /// Whether events are being fetched, which holds back "No events".
  final bool isLoading;

  /// Called with the event whose row was tapped. Null leaves rows inert.
  final ValueChanged<CalendarEventItem>? onEventTap;

  /// Called with the holiday whose banner was tapped. Null leaves it inert.
  final ValueChanged<CalendarHolidayItem>? onHolidayTap;

  /// The first event after these dates, named under an empty week's "Nothing
  /// this week". Null leaves the link out.
  final CalendarEventItem? nextEvent;

  /// Called with [nextEvent] when its link is tapped. Null leaves it out.
  final ValueChanged<CalendarEventItem>? onNextEventTap;

  /// Space left under the last date, clear of a floating + button.
  static const double bottomPadding = 88;

  @override
  State<CalendarAgendaList> createState() => _CalendarAgendaListState();
}

class _CalendarAgendaListState extends State<CalendarAgendaList> {
  final ScrollController _scroll = ScrollController();

  // Each date's heading, by its key, so a tap in the strip can find it.
  final Map<String, GlobalKey> _headings = {};

  @override
  void initState() {
    super.initState();
    _openSpan();
  }

  @override
  void didUpdateWidget(CalendarAgendaList oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.days;
    final after = widget.days;
    final moved =
        before.isEmpty ||
        after.isEmpty ||
        !CalendarDates.isSameDay(before.first.day, after.first.day);
    if (moved) _openSpan();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// After the next layout, shows today when the span holds it, and its
  /// first date otherwise.
  void _openSpan() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final hasToday = widget.days.any(
        (d) => CalendarDates.isSameDay(d.day, widget.today),
      );
      if (hasToday) {
        _reveal(widget.today, animate: false);
      } else if (_scroll.hasClients) {
        _scroll.jumpTo(0);
      }
    });
  }

  /// Scrolls [day]'s heading to the top, or as near as the list allows.
  void _reveal(DateTime day, {required bool animate}) {
    final target = _headings[CalendarDates.key(day)]?.currentContext;
    if (target == null) return;
    Scrollable.ensureVisible(
      target,
      duration: animate && !reduceMotionOf(context)
          ? const Duration(milliseconds: 250)
          : Duration.zero,
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onEventTap = widget.onEventTap;
    final onHolidayTap = widget.onHolidayTap;
    final byHolidayDay = holidaysByDay(widget.holidays);
    final weekHolidays = [
      for (final group in widget.days)
        ...?byHolidayDay[CalendarDates.key(group.day)],
    ];
    final next = widget.nextEvent;
    final onNextEventTap = widget.onNextEventTap;
    final emptyWeek =
        !widget.isLoading && widget.days.every((d) => d.events.isEmpty);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AgendaWeekStrip(
          days: widget.days,
          today: widget.today,
          onDayTap: (day) => _reveal(day, animate: true),
        ),
        if (widget.canToggleHolidays && widget.onShowHolidaysChanged != null)
          HolidayAgendaToggle(
            showHolidays: widget.showHolidays,
            onChanged: widget.onShowHolidaysChanged!,
          ),
        Expanded(
          child: SingleChildScrollView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(
              bottom: CalendarAgendaList.bottomPadding,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (emptyWeek)
                  AgendaEmptyWeek(
                    key: const ValueKey('calendar_agenda_empty_week'),
                    next: next,
                    onNextTap: next == null || onNextEventTap == null
                        ? null
                        : () => onNextEventTap(next),
                    holidays: weekHolidays,
                    onHolidayTap: onHolidayTap,
                  ),
                if (!emptyWeek)
                  for (final group in widget.days) ...[
                    KeyedSubtree(
                      key: _headings.putIfAbsent(
                        CalendarDates.key(group.day),
                        GlobalKey.new,
                      ),
                      child: AgendaDayHeader(
                        key: ValueKey(
                          'calendar_agenda_day_${CalendarDates.key(group.day)}',
                        ),
                        day: group.day,
                        today: widget.today,
                      ),
                    ),
                    for (final holiday
                        in byHolidayDay[CalendarDates.key(group.day)] ??
                            const <CalendarHolidayItem>[])
                      Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spacingMd,
                          vertical: tokens.spacingXs / 2,
                        ),
                        child: CalendarHolidayChip(
                          holiday: holiday,
                          onTap: onHolidayTap == null
                              ? null
                              : () => onHolidayTap(holiday),
                        ),
                      ),
                    for (final item in group.events)
                      AgendaEventRow(
                        key: ValueKey('calendar_agenda_${item.key}'),
                        item: item,
                        onTap: onEventTap == null
                            ? null
                            : () => onEventTap(item),
                      ),
                    if (group.events.isEmpty && !widget.isLoading)
                      Padding(
                        key: ValueKey(
                          'calendar_agenda_empty_'
                          '${CalendarDates.key(group.day)}',
                        ),
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spacingMd,
                          vertical: tokens.spacingXs,
                        ),
                        child: Text(
                          'No events',
                          style: TextStyle(
                            fontSize: 13,
                            color: tokens.mutedForeground,
                          ),
                        ),
                      ),
                  ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
