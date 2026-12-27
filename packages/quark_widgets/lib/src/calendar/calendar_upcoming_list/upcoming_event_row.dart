import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/calendar_event_item.dart';
import '../../models/calendar_repeat.dart';
import '../../theme/quark_tokens.dart';
import '../calendar_event_chip.dart';
import '../calendar_event_people.dart';
import '../calendar_labels.dart';
import '../calendar_reminders.dart';
import '../calendar_text_metrics.dart';

/// One event in `CalendarUpcomingList`: when, what, where, how it repeats and
/// until when in plain English (#4815), whose it is as avatars (#4835), and
/// its reminder. A daily series is listed once, so its row says "Every day"
/// (#4860).
///
/// A reminder that is due (see `CalendarReminders.isDue`) shows as a
/// warning-tinted "Starts in 20 min", or "Today" for an all-day event, instead
/// of the bell: in the MVP this list is the only place a reminder surfaces.
///
/// Key prefixes: `calendar_upcoming_<item.key>` on the row and
/// `calendar_private_<item.key>` on a private event's lock icon (#4840).
class UpcomingEventRow extends StatelessWidget {
  /// Creates the row for [item], judged against [now].
  const UpcomingEventRow({
    required this.item,
    required this.now,
    required this.compact,
    this.onTap,
    super.key,
  });

  /// The occurrence to show.
  final CalendarEventItem item;

  /// The current time, which decides whether its reminder is due.
  final DateTime now;

  /// Whether the row sits in a phone-width list: the reminder shrinks to its
  /// bell, and a due reminder moves under the title.
  final bool compact;

  /// Called when the row is tapped.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final color = eventColor(tokens, item.colorIndex);
    final due = CalendarReminders.isDue(item, now);
    final when = item.allDay
        ? 'All day'
        : CalendarLabels.time(item.start, use24Hour: use24Hour);
    final span = item.allDay
        ? ''
        : CalendarLabels.timeRange(item.start, item.end, use24Hour: use24Hour);
    final reminder = item.reminderMinutes == null
        ? null
        : CalendarLabels.reminder(
            item.reminderMinutes!,
            allDay: item.allDay,
            use24Hour: use24Hour,
          );
    final repeatText = item.repeat == CalendarRepeat.none
        ? ''
        : CalendarLabels.repeatSummary(
            item.repeat,
            item.start,
            interval: item.repeatInterval,
            weekdays: item.repeatWeekdays,
            monthlyBy: item.repeatMonthlyBy,
            until: item.repeatUntil,
          );
    final meta = [
      if (span.isNotEmpty) span,
      if (item.location.isNotEmpty) item.location,
      if (repeatText.isNotEmpty) repeatText,
    ];
    final forWhom = CalendarLabels.forPeople(
      item.people,
      household: item.household,
    );
    final metaStyle = TextStyle(
      fontSize: 12.5,
      color: tokens.secondaryForeground,
    );

    final duePill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: tokens.warning.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tokens.warning.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 5,
        children: [
          Icon(
            QuarkIcons.notifications_outlined,
            size: 13,
            color: tokens.warning,
          ),
          // Wraps rather than overflows where large text outgrows the row.
          Flexible(
            child: Text(
              CalendarReminders.dueLabel(item, now),
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: tokens.foreground,
              ),
            ),
          ),
        ],
      ),
    );

    return Semantics(
      button: onTap != null,
      label: [
        item.title,
        if (item.allDay) 'all day' else span,
        if (item.location.isNotEmpty) item.location,
        if (repeatText.isNotEmpty) repeatText,
        if (forWhom.isNotEmpty) forWhom,
        if (item.isPrivate) 'only you can see this',
        if (due)
          CalendarReminders.dueLabel(item, now)
        else if (reminder != null)
          'reminder $reminder',
      ].join(', '),
      excludeSemantics: true,
      // Excluding the child's semantics drops its tap too, so the node
      // carries its own, or a screen reader cannot press it (#2603).
      onTap: onTap,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        key: ValueKey('calendar_upcoming_${item.key}'),
        onTap: onTap,
        child: ConstrainedBox(
          // A one-line row, all day with nothing under its title, is still a
          // whole finger tall (#2939).
          constraints: const BoxConstraints(
            minHeight: kMinInteractiveDimension,
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 16 : 16,
              vertical: compact ? 10 : 12,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: compact ? 10 : 14,
              children: [
                SizedBox(
                  // Wide enough for "12:30 PM" on one line at any text size,
                  // the same on every row so the dots line up.
                  width: math.max(
                    compact ? 58 : 72,
                    calendarTextWidth(context, [
                      'All day',
                      CalendarLabels.time(
                        DateTime(2000, 1, 1, 12, 30),
                        use24Hour: use24Hour,
                      ),
                    ], metaStyle),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      when,
                      style: metaStyle.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(item.allDay ? 3 : 5),
                    ),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 3,
                    children: [
                      Row(
                        spacing: 6,
                        children: [
                          if (item.isPrivate)
                            Icon(
                              QuarkIcons.lock_outline,
                              key: ValueKey('calendar_private_${item.key}'),
                              size: 15,
                              color: tokens.secondaryForeground,
                            ),
                          Expanded(
                            child: Text(
                              item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                                color: tokens.foreground,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (meta.isNotEmpty)
                        Text(
                          meta.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: metaStyle,
                        ),
                      if (due && compact) duePill,
                    ],
                  ),
                ),
                if (item.people.isNotEmpty)
                  CalendarEventPeople(people: item.people),
                if (due && !compact)
                  duePill
                else if (reminder != null && !due)
                  Tooltip(
                    message: reminder,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 5,
                      children: [
                        Icon(
                          QuarkIcons.notifications_outlined,
                          size: 15,
                          color: tokens.secondaryForeground,
                        ),
                        if (!compact) Text(reminder, style: metaStyle),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
