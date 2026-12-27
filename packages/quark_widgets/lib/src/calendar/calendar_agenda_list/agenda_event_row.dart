import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/calendar_event_item.dart';
import '../../models/calendar_repeat.dart';
import '../../theme/quark_tokens.dart';
import '../calendar_event_chip.dart';
import '../calendar_event_people.dart';
import '../calendar_labels.dart';
import '../calendar_text_metrics.dart';

/// One event in `CalendarAgendaList`: its times, a bar in its color, its
/// title on one line, where it is, how it repeats in plain English (#4815),
/// and whose it is as avatars at the end (#4835).
///
/// The times' column widens with the text size, so a large text setting
/// never cuts a time off (#4869). The title never wraps: a long one ends in an ellipsis on its one line,
/// where a narrow week's columns broke titles in the middle of a word
/// (#4231).
///
/// Key prefixes: `calendar_private_<item.key>` on a private event's lock icon
/// (#4840); the list keys the row `calendar_agenda_<item.key>`.
class AgendaEventRow extends StatelessWidget {
  /// Creates the row for [item].
  const AgendaEventRow({required this.item, this.onTap, super.key});

  /// The occurrence to show.
  final CalendarEventItem item;

  /// Called when the row is tapped. Null leaves it inert.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final start = item.allDay
        ? 'All day'
        : CalendarLabels.time(item.start, use24Hour: use24Hour);
    final end = item.allDay
        ? null
        : CalendarLabels.time(item.end, use24Hour: use24Hour);
    final timeStyle = TextStyle(
      fontSize: 12.5,
      color: tokens.secondaryForeground,
      fontFeatures: const [FontFeature.tabularFigures()],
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
      if (item.location.isNotEmpty) item.location,
      if (repeatText.isNotEmpty) repeatText,
    ];
    final forWhom = CalendarLabels.forPeople(
      item.people,
      household: item.household,
    );

    return Semantics(
      button: onTap != null,
      label: [
        item.title,
        if (item.allDay)
          'all day'
        else
          CalendarLabels.timeRange(item.start, item.end, use24Hour: use24Hour),
        if (item.location.isNotEmpty) item.location,
        if (repeatText.isNotEmpty) repeatText,
        if (forWhom.isNotEmpty) forWhom,
        if (item.isPrivate) 'only you can see this',
      ].join(', '),
      excludeSemantics: true,
      // Excluding the child's semantics drops its tap too, so the node
      // carries its own (#2603).
      onTap: onTap,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        onTap: onTap,
        child: ConstrainedBox(
          // A one-line all-day row is still a whole finger tall.
          constraints: const BoxConstraints(
            minHeight: kMinInteractiveDimension,
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacingMd,
              vertical: tokens.spacingSm,
            ),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: tokens.spacingSm,
                children: [
                  SizedBox(
                    // Wide enough for "12:30 PM" at any text size, the same
                    // on every row so the bars line up.
                    width: math.max(
                      64,
                      calendarTextWidth(context, [
                        'All day',
                        CalendarLabels.time(
                          DateTime(2000, 1, 1, 12, 30),
                          use24Hour: use24Hour,
                        ),
                      ], timeStyle),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(
                          start,
                          maxLines: 1,
                          style: timeStyle.copyWith(color: tokens.foreground),
                        ),
                        if (end != null)
                          Text(end, maxLines: 1, style: timeStyle),
                      ],
                    ),
                  ),
                  Container(
                    width: 4,
                    decoration: BoxDecoration(
                      color: eventColor(tokens, item.colorIndex),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      spacing: 2,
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
                                softWrap: false,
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
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: tokens.secondaryForeground,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (item.people.isNotEmpty)
                    Center(child: CalendarEventPeople(people: item.people)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
