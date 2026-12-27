import 'package:material_ui/material_ui.dart';

import '../../models/calendar_event_item.dart';
import '../../models/calendar_repeat.dart';
import '../../theme/quark_tokens.dart';
import '../calendar_event_chip.dart';
import '../calendar_event_people.dart';
import '../calendar_labels.dart';

/// One matching event row in `CalendarSearchResults` (#4825): its color dot,
/// title, date in words, time, place, and the people it is for.
///
/// Key prefixes: `calendar_search_result_<item.key>` on the row.
class CalendarSearchResultRow extends StatelessWidget {
  /// Creates the row for [item].
  const CalendarSearchResultRow({
    required this.item,
    required this.compact,
    this.onTap,
    super.key,
  });

  /// The occurrence to show.
  final CalendarEventItem item;

  /// Whether the row sits in a phone-width list.
  final bool compact;

  /// Called when the row is tapped.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final color = eventColor(tokens, item.colorIndex);
    final dateText = CalendarLabels.date(item.start);
    final timeText = item.allDay
        ? 'All day'
        : CalendarLabels.timeRange(item.start, item.end, use24Hour: use24Hour);
    final forWhom = CalendarLabels.forPeople(
      item.people,
      household: item.household,
    );
    final metaStyle = TextStyle(
      fontSize: 12.5,
      color: tokens.secondaryForeground,
    );

    return Semantics(
      button: onTap != null,
      label: [
        item.title,
        dateText,
        timeText,
        if (item.location.isNotEmpty) item.location,
        if (item.repeat != CalendarRepeat.none)
          CalendarLabels.repeat(item.repeat, item.start),
        if (forWhom.isNotEmpty) forWhom,
      ].join(', '),
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        key: ValueKey('calendar_search_result_${item.key}'),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: kMinInteractiveDimension,
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 16,
              vertical: compact ? 10 : 12,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: compact ? 10 : 14,
              children: [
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
                      Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: tokens.foreground,
                        ),
                      ),
                      Text(
                        '$dateText · $timeText',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: metaStyle.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (item.location.isNotEmpty)
                        Text(
                          item.location,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: metaStyle,
                        ),
                    ],
                  ),
                ),
                if (item.people.isNotEmpty)
                  CalendarEventPeople(people: item.people),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
