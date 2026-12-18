import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/calendar_event_item.dart';
import '../models/calendar_repeat.dart';
import '../theme/quark_tokens.dart';
import 'calendar_event_chip.dart';
import 'calendar_followed_event_view/followed_event_detail_line.dart';
import 'calendar_labels.dart';

/// An event of a followed calendar, to read (#4885): its title in the
/// calendar's color, when it is, how it repeats, where, its notes, and
/// "From [calendarName]". It has no Edit or Delete, since the calendar's
/// owner keeps it; **Copy to my calendar** takes their place.
///
/// The caller puts it in a sheet or a dialog. It does not close itself.
///
/// Key prefixes: `followed_event_from`, `followed_event_copy` and
/// `followed_event_close`.
///
/// ```dart
/// CalendarFollowedEventView(
///   event: item,
///   calendarName: 'School terms',
///   onCopy: () => copyToMyCalendar(item),
///   onClose: () => Navigator.of(context).pop(),
/// );
/// ```
class CalendarFollowedEventView extends StatelessWidget {
  /// Creates the view of [event].
  const CalendarFollowedEventView({
    required this.event,
    required this.calendarName,
    required this.onCopy,
    required this.onClose,
    this.notes = '',
    super.key,
  });

  /// The occurrence that was opened.
  final CalendarEventItem event;

  /// The name of the calendar it comes from.
  final String calendarName;

  /// The event's notes; empty leaves them out.
  final String notes;

  /// Called when Copy to my calendar is pressed.
  final VoidCallback onCopy;

  /// Called when Close is pressed.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final text = Theme.of(context).textTheme;
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final when = event.allDay
        ? CalendarLabels.dayTitle(event.start)
        : '${CalendarLabels.dayTitle(event.start)}, '
              '${CalendarLabels.timeRange(event.start, event.end, use24Hour: use24Hour)}';
    return SingleChildScrollView(
      padding: EdgeInsets.all(tokens.spacingLg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              ExcludeSemantics(
                child: Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: eventColor(tokens, event.colorIndex),
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              SizedBox(width: tokens.spacingSm),
              Expanded(
                child: Text(
                  event.title.isEmpty ? '(No title)' : event.title,
                  style: text.titleLarge,
                ),
              ),
            ],
          ),
          FollowedEventDetailLine(
            icon: QuarkIcons.calendar_month_outlined,
            text: when,
          ),
          if (event.repeat != CalendarRepeat.none)
            FollowedEventDetailLine(
              icon: QuarkIcons.event_repeat_outlined,
              text: CalendarLabels.repeatSummary(
                event.repeat,
                event.start,
                interval: event.repeatInterval,
                weekdays: event.repeatWeekdays,
                monthlyBy: event.repeatMonthlyBy,
                until: event.repeatUntil,
              ),
            ),
          if (event.location.isNotEmpty)
            FollowedEventDetailLine(
              icon: QuarkIcons.location_on_outlined,
              text: event.location,
            ),
          if (notes.isNotEmpty)
            FollowedEventDetailLine(
              icon: QuarkIcons.notes_rounded,
              text: notes,
            ),
          SizedBox(height: tokens.spacingMd),
          Text(
            'From $calendarName',
            key: const ValueKey('followed_event_from'),
            style: text.bodySmall?.copyWith(color: tokens.mutedForeground),
          ),
          SizedBox(height: tokens.spacingLg),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              TextButton(
                key: const ValueKey('followed_event_close'),
                onPressed: onClose,
                child: const Text('Close'),
              ),
              FilledButton(
                key: const ValueKey('followed_event_copy'),
                onPressed: onCopy,
                child: const Text('Copy to my calendar'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
