import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/calendar_day_events.dart';
import '../models/calendar_event_item.dart';
import '../models/calendar_holiday_item.dart';
import '../theme/quark_tokens.dart';
import 'calendar_dates.dart';
import 'calendar_upcoming_list/upcoming_day_header.dart';
import 'calendar_upcoming_list/upcoming_event_row.dart';

/// What is next, as a list grouped by date: the calendar's Upcoming view, and
/// in the MVP the one place reminders show (#4860).
///
/// Only dates with events are listed. Each is headed "Today", "Tomorrow" or
/// its weekday while it is within the coming week, and after that by its date
/// and how far off it is, "Tue, Jan 12 · in 3 weeks", over a card of its
/// events. An event whose reminder is due at [now] says how soon it starts.
/// With [hasMore], a **Show more** button under the list calls [onShowMore],
/// and shows a loader while [isLoadingMore].
///
/// Loading, error and empty are inputs. The spinner and the error text stand
/// in for the list only while [days] holds nothing; with events on screen, the
/// error sits above them. Empty reads "Nothing coming up" and offers
/// [onAddEvent].
///
/// Key prefixes: `calendar_upcoming_<item.key>` on each row,
/// `calendar_upcoming_more` on Show more, and `calendar_upcoming_add` on the
/// empty state's button.
///
/// ```dart
/// CalendarUpcomingList(
///   days: controller.upcoming,
///   today: today,
///   now: now,
///   isLoading: controller.isLoading,
///   error: controller.error,
///   hasMore: controller.hasMoreUpcoming,
///   onShowMore: controller.showMoreUpcoming,
///   onEventTap: (item) => edit(item.eventId),
///   onAddEvent: createNew,
/// );
/// ```
class CalendarUpcomingList extends StatelessWidget {
  /// Creates the list of [days].
  const CalendarUpcomingList({
    required this.days,
    required this.today,
    required this.now,
    this.holidays = const [],
    this.isLoading = false,
    this.error,
    this.onEventTap,
    this.onAddEvent,
    this.onRetry,
    this.hasMore = false,
    this.isLoadingMore = false,
    this.onShowMore,
    super.key,
  });

  /// The dates to list, in order. Dates without events are skipped.
  final List<CalendarDayEvents> days;

  /// Today's date, which names the first headings.
  final DateTime today;

  /// The current time, which decides which reminders are due.
  final DateTime now;

  /// Read-only public holidays used solely to annotate headings of days that
  /// already have household events (#4887). Never creates empty holiday cards.
  final List<CalendarHolidayItem> holidays;

  /// Whether events are being fetched. Shows a loader while there are none.
  final bool isLoading;

  /// A sentence the caller composed about a failed fetch, or null.
  final String? error;

  /// Called with the event whose row was tapped.
  final ValueChanged<CalendarEventItem>? onEventTap;

  /// Called by the empty state's "Add an event". Null hides the button.
  final VoidCallback? onAddEvent;

  /// Called by the "Try again" under [error], keyed
  /// `calendar_upcoming_retry`. Null hides the button.
  final VoidCallback? onRetry;

  /// Whether there are more events than [days] holds, which shows the
  /// **Show more** button.
  final bool hasMore;

  /// Whether more events are being fetched: the button shows a loader.
  final bool isLoadingMore;

  /// Called by **Show more**. Null hides the button.
  final VoidCallback? onShowMore;

  /// Below this width the list runs edge to edge in the phone layout.
  static const double compactWidth = 600;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final byHolidayDay = holidaysByDay(holidays);
    final groups = [
      for (final day in days)
        if (day.events.isNotEmpty) day,
    ];
    final errorText = error == null
        ? null
        : Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: tokens.error),
                ),
                if (onRetry != null) ...[
                  SizedBox(height: tokens.spacingSm),
                  FilledButton(
                    key: const ValueKey('calendar_upcoming_retry'),
                    onPressed: onRetry,
                    child: const Text('Try again'),
                  ),
                ],
              ],
            ),
          );

    if (groups.isEmpty) {
      if (isLoading) return const Center(child: QuarkLoader());
      if (errorText != null) return Center(child: errorText);
      return EmptyStateWidget(
        icon: QuarkIcons.view_agenda_outlined,
        headline: 'Nothing coming up',
        subtext:
            'Events you add show up here, along with any reminders you set.',
        action: onAddEvent == null
            ? null
            : FilledButton.icon(
                key: const ValueKey('calendar_upcoming_add'),
                onPressed: onAddEvent,
                icon: const Icon(QuarkIcons.add, size: 18),
                label: const Text('Add an event'),
              ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < compactWidth;
        return ListView(
          padding: EdgeInsets.symmetric(
            horizontal: compact
                ? 0
                : ((constraints.maxWidth - 760) / 2).clamp(
                    tokens.spacingMd,
                    double.infinity,
                  ),
            vertical: compact ? 0 : tokens.spacingLg,
          ),
          children: [
            ?errorText,
            for (final group in groups) ...[
              Padding(
                padding: EdgeInsets.fromLTRB(
                  compact ? 16 : 4,
                  compact ? 14 : 0,
                  16,
                  compact ? 6 : 8,
                ),
                child: UpcomingDayHeader(
                  day: group.day,
                  today: today,
                  holidays:
                      byHolidayDay[CalendarDates.key(group.day)] ?? const [],
                ),
              ),
              Container(
                margin: EdgeInsets.only(bottom: compact ? 0 : 20),
                decoration: BoxDecoration(
                  color: tokens.card,
                  borderRadius: compact
                      ? null
                      : BorderRadius.circular(tokens.radiusLg),
                  border: compact
                      ? Border.symmetric(
                          horizontal: BorderSide(color: tokens.border),
                        )
                      : Border.all(color: tokens.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (final (index, item) in group.events.indexed) ...[
                      if (index > 0) Divider(height: 1, color: tokens.border),
                      UpcomingEventRow(
                        item: item,
                        now: now,
                        compact: compact,
                        onTap: onEventTap == null
                            ? null
                            : () => onEventTap!(item),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            if (hasMore && onShowMore != null)
              Padding(
                padding: EdgeInsets.all(tokens.spacingMd),
                child: Center(
                  child: OutlinedButton(
                    key: const ValueKey('calendar_upcoming_more'),
                    onPressed: isLoadingMore ? null : onShowMore,
                    child: isLoadingMore
                        ? const QuarkLoader(size: 20)
                        : const Text('Show more'),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
