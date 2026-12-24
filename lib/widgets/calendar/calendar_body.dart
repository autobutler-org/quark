import 'package:material_ui/material_ui.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/widgets/calendar/calendar_swipe_detector.dart';
import 'package:quark/widgets/error_banner.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Everything under the Calendar page's bars: the view on show, a due
/// reminder above it, and the loading and error states around it.
///
/// List (#4231) is the week as a list by day under a strip of its dates, and
/// pulls to refresh with [onRefresh], since a phone's bar has no refresh
/// button. An empty week names [nextEvent], and [onNextEventTap] goes there.
/// On a phone Month lists the selected date, [anchor], under its grid
/// (#4862), and its list pulls to refresh the same way.
///
/// Upcoming lists what is next however far ahead (#4860), with Show more
/// calling [onShowMore] while [hasMoreUpcoming].
///
/// On Day, Week, Month and List a horizontal swipe steps one span back or
/// forward, the phone's stand-in for the arrows. The view tracks the finger and then
/// snaps; see [CalendarSwipeDetector]. Upcoming shows due reminders in its
/// own rows, so it has no reminder bar.
///
/// A load that fails before anything has shown fills the body with a retry;
/// one that fails later keeps the last view on show under an [ErrorBanner]
/// with its own Try again (#2540). Upcoming words its own error, Try again
/// included.
///
/// Month rows start on [firstWeekday], the same weekday the page loaded the
/// span with (#2539). An empty Month or Day says so over its grid and offers
/// [onAddEvent], but not while [isLoading], when an empty span only means the
/// new one has not arrived yet (#2538).
///
/// With [onEventReschedule], Day and Week let an event be dragged, or moved
/// with Alt and the arrows, to a new time or length (#2526).
///
/// Key prefixes: `calendar_retry` on the first load's retry button,
/// `calendar_error_retry` on a later failed load's, `calendar_upcoming_retry`
/// on Upcoming's, and the keys of the package widget on show.
class CalendarBody extends StatelessWidget {
  /// Creates the body for [view].
  const CalendarBody({
    required this.view,
    required this.anchor,
    required this.days,
    required this.today,
    required this.now,
    required this.occurrences,
    required this.upcoming,
    required this.agenda,
    this.holidays = const [],
    this.upcomingHolidays = const [],
    this.canToggleHolidays = false,
    this.showHolidays = true,
    this.onShowHolidaysChanged,
    required this.isInitialLoad,
    required this.isLoading,
    required this.firstWeekday,
    required this.onPrevious,
    required this.onNext,
    required this.onRetry,
    required this.onRefresh,
    required this.onDayTap,
    required this.onDaySelected,
    required this.onCreateOn,
    required this.onCreateAt,
    required this.onEventTap,
    this.onHolidayTap,
    required this.onAddEvent,
    this.onEventReschedule,
    this.dueReminder,
    this.onDismissReminder,
    this.nextEvent,
    this.onNextEventTap,
    this.hasMoreUpcoming = false,
    this.isLoadingMoreUpcoming = false,
    this.onShowMore,
    this.error,
    super.key,
  });

  final CalendarView view;
  final DateTime anchor;

  /// The dates the view spans.
  final List<DateTime> days;
  final DateTime today;
  final DateTime now;

  /// The occurrences in [days].
  final List<CalendarEventItem> occurrences;

  /// What is next, for Upcoming.
  final List<CalendarDayEvents> upcoming;

  /// The view's dates with their events, for List.
  final List<CalendarDayEvents> agenda;

  /// Read-only public holidays in the view's span (#4887).
  final List<CalendarHolidayItem> holidays;

  /// Read-only public holidays for annotating Upcoming day headings (#4887).
  final List<CalendarHolidayItem> upcomingHolidays;

  /// Whether the household has holidays enabled so the agenda offers a
  /// personal **Show holidays** switch (#4887).
  final bool canToggleHolidays;

  /// Whether holidays are currently shown for the signed-in account.
  final bool showHolidays;

  /// Called when the signed-in person toggles **Show holidays** from the
  /// agenda (#4887).
  final ValueChanged<bool>? onShowHolidaysChanged;

  /// Whether nothing has loaded yet.
  final bool isInitialLoad;

  /// Whether a load is in flight, which holds back the empty states.
  final bool isLoading;

  /// The weekday month rows start on.
  final int firstWeekday;

  /// The reminder to show above the view, or null.
  final CalendarEventItem? dueReminder;

  /// The page's sentence about a failed load, or null.
  final String? error;

  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onRetry;

  /// Reloads from a pull on List or a phone's Month.
  final Future<void> Function() onRefresh;

  /// Opens a date in Day view.
  final ValueChanged<DateTime> onDayTap;

  /// Selects a date in a phone's Month, which lists its events under the
  /// grid.
  final ValueChanged<DateTime> onDaySelected;

  /// Creates an all-day event on a date: a month cell's long press or add,
  /// or a phone's empty date.
  final ValueChanged<DateTime> onCreateOn;

  /// Creates a timed event from an hour: an empty slot's tap.
  final ValueChanged<DateTime> onCreateAt;

  /// Opens an event to read.
  final ValueChanged<CalendarEventItem> onEventTap;

  /// Opens a read-only public holiday sheet (#4887).
  final ValueChanged<CalendarHolidayItem>? onHolidayTap;

  /// Creates an event from an empty Month, Day or Upcoming.
  final VoidCallback onAddEvent;

  /// Moves an occurrence to a new start and end: a drag or a key press on
  /// Day or Week. Null leaves events where they are.
  final void Function(CalendarEventItem item, DateTime start, DateTime end)?
  onEventReschedule;

  /// Hides [dueReminder].
  final ValueChanged<CalendarEventItem>? onDismissReminder;

  /// The first event after an empty List week, or null.
  final CalendarEventItem? nextEvent;

  /// Goes to [nextEvent]'s week.
  final ValueChanged<CalendarEventItem>? onNextEventTap;

  /// Whether Upcoming has more to show.
  final bool hasMoreUpcoming;

  /// Whether Upcoming's next page is loading.
  final bool isLoadingMoreUpcoming;

  /// Shows Upcoming's next page.
  final VoidCallback? onShowMore;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;

    if (isInitialLoad && view != CalendarView.upcoming) {
      if (error != null) {
        return EmptyStateWidget(
          icon: QuarkIcons.error_outline,
          headline: "Couldn't load your calendar",
          subtext: error,
          action: FilledButton(
            key: const ValueKey('calendar_retry'),
            onPressed: onRetry,
            child: const Text('Try again'),
          ),
        );
      }
      return const Center(child: QuarkLoader());
    }

    final Widget content = switch (view) {
      // On a phone the anchor is the selected date, listed under the grid
      // (#4862); pulling the list refreshes, as List's does.
      CalendarView.month => RefreshIndicator(
        onRefresh: onRefresh,
        child: CalendarMonthView(
          selectedDay: anchor,
          today: today,
          events: occurrences,
          holidays: holidays,
          firstWeekday: firstWeekday,
          isLoading: isLoading,
          onDaySelected: onDaySelected,
          onDayOpen: onDayTap,
          onDayLongPress: onCreateOn,
          onAddTap: onCreateOn,
          onEventTap: onEventTap,
          onHolidayTap: onHolidayTap,
          onAddEvent: onAddEvent,
          onAddOn: onCreateOn,
        ),
      ),
      // One timeline across steps, so a new span keeps the hours on show
      // rather than scrolling back to the morning (#2887).
      CalendarView.week || CalendarView.day => CalendarTimeGrid(
        days: days,
        today: today,
        now: now,
        events: occurrences,
        holidays: holidays,
        isLoading: isLoading,
        onSlotTap: onCreateAt,
        onEventTap: onEventTap,
        onHolidayTap: onHolidayTap,
        onEventReschedule: onEventReschedule,
        onDayTap: onDayTap,
        onAddEvent: onAddEvent,
      ),
      CalendarView.list => RefreshIndicator(
        onRefresh: onRefresh,
        child: CalendarAgendaList(
          days: agenda,
          today: today,
          holidays: holidays,
          canToggleHolidays: canToggleHolidays,
          showHolidays: showHolidays,
          onShowHolidaysChanged: onShowHolidaysChanged,
          isLoading: isLoading,
          onEventTap: onEventTap,
          onHolidayTap: onHolidayTap,
          nextEvent: nextEvent,
          onNextEventTap: onNextEventTap,
        ),
      ),
      CalendarView.upcoming => CalendarUpcomingList(
        days: upcoming,
        today: today,
        now: now,
        holidays: upcomingHolidays,
        // Upcoming loads on entry, so an empty list while it does is not
        // yet "Nothing coming up".
        isLoading: isLoading,
        error: error,
        onEventTap: onEventTap,
        onAddEvent: onAddEvent,
        onRetry: onRetry,
        hasMore: hasMoreUpcoming,
        isLoadingMore: isLoadingMoreUpcoming,
        onShowMore: onShowMore,
      ),
    };

    final reminder = dueReminder;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (reminder != null && view != CalendarView.upcoming)
          Padding(
            padding: EdgeInsets.all(tokens.spacingSm),
            child: CalendarReminderBanner(
              item: reminder,
              now: now,
              onOpen: () => onEventTap(reminder),
              onDismiss: onDismissReminder == null
                  ? null
                  : () => onDismissReminder!(reminder),
            ),
          ),
        if (error != null && view != CalendarView.upcoming)
          Padding(
            padding: EdgeInsets.all(tokens.spacingSm),
            child: Row(
              children: [
                Expanded(child: ErrorBanner(message: error)),
                SizedBox(width: tokens.spacingSm),
                FilledButton(
                  key: const ValueKey('calendar_error_retry'),
                  onPressed: onRetry,
                  child: const Text('Try again'),
                ),
              ],
            ),
          ),
        Expanded(
          child: view == CalendarView.upcoming
              ? content
              : CalendarSwipeDetector(
                  onPrevious: onPrevious,
                  onNext: onNext,
                  child: content,
                ),
        ),
      ],
    );
  }
}
