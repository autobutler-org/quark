import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/calendar_event_item.dart';
import '../../models/calendar_holiday_item.dart';
import '../../theme/quark_tokens.dart';
import '../calendar_agenda_list/agenda_day_header.dart';
import '../calendar_agenda_list/agenda_event_row.dart';
import '../calendar_dates.dart';
import '../calendar_empty_notice.dart';
import '../calendar_holiday_chip.dart';
import '../calendar_labels.dart';

/// The selected date's events under a phone's month in `CalendarMonthView`
/// (#4862): its heading, then each event as the List view draws it, or "Nothing
/// on this day" with an "Add an event" for that date.
///
/// The heading opens the date in the Day view with [onOpen]. While
/// [isLoading] an empty date says nothing, since its events may only not have
/// arrived. The list scrolls, and its foot leaves room for a floating +
/// button.
///
/// Key prefixes: `calendar_month_day_heading` on the heading,
/// `calendar_month_day_event_<item.key>` on each event row,
/// `calendar_month_day_empty_<dateKey>` on the empty date's notice, and
/// `calendar_month_day_add` on its button.
class MonthDayList extends StatelessWidget {
  /// Creates the list of [events] on [day].
  const MonthDayList({
    required this.day,
    required this.today,
    required this.events,
    this.holidays = const [],
    this.isLoading = false,
    this.onOpen,
    this.onEventTap,
    this.onHolidayTap,
    this.onAdd,
    super.key,
  });

  /// The selected date.
  final DateTime day;

  /// Today's date, which the heading names.
  final DateTime today;

  /// The occurrences on [day], in the order to list them.
  final List<CalendarEventItem> events;

  /// Read-only public holidays on [day], shown above [events] (#4887).
  final List<CalendarHolidayItem> holidays;

  /// Whether events are being fetched, which holds back the empty notice.
  final bool isLoading;

  /// Called by a tap on the heading. Null leaves it inert.
  final VoidCallback? onOpen;

  /// Called with the event whose row was tapped. Null leaves rows inert.
  final ValueChanged<CalendarEventItem>? onEventTap;

  /// Called with the holiday whose banner was tapped. Null leaves it inert.
  final ValueChanged<CalendarHolidayItem>? onHolidayTap;

  /// Called by the empty date's "Add an event". Null hides the button.
  final VoidCallback? onAdd;

  /// Space left under the last row, clear of a floating + button.
  static const double bottomPadding = 88;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onOpen = this.onOpen;
    final onEventTap = this.onEventTap;
    final onHolidayTap = this.onHolidayTap;
    return ListView(
      // Always scrollable, so a RefreshIndicator around it can pull to
      // refresh even when the date has one event.
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: bottomPadding),
      children: [
        Semantics(
          button: onOpen != null,
          child: InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: const ValueKey('calendar_month_day_heading'),
            onTap: onOpen,
            child: ConstrainedBox(
              // A finger's target, though its words are one short line.
              constraints: const BoxConstraints(
                minHeight: kMinInteractiveDimension,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: AgendaDayHeader(day: day, today: today),
                  ),
                  if (onOpen != null)
                    Padding(
                      padding: EdgeInsets.only(
                        top: tokens.spacingSm,
                        right: tokens.spacingSm,
                      ),
                      child: Icon(
                        QuarkIcons.chevron_right,
                        size: 20,
                        semanticLabel:
                            'Open ${CalendarLabels.dayTitle(day)} in Day view',
                        color: tokens.secondaryForeground,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        for (final holiday in holidays)
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacingMd,
              vertical: tokens.spacingXs / 2,
            ),
            child: CalendarHolidayChip(
              holiday: holiday,
              onTap: onHolidayTap == null ? null : () => onHolidayTap(holiday),
            ),
          ),
        for (final item in events)
          AgendaEventRow(
            key: ValueKey('calendar_month_day_event_${item.key}'),
            item: item,
            onTap: onEventTap == null ? null : () => onEventTap(item),
          ),
        if (events.isEmpty && !isLoading)
          Padding(
            padding: EdgeInsets.all(tokens.spacingSm),
            child: Center(
              child: CalendarEmptyNotice(
                key: ValueKey(
                  'calendar_month_day_empty_${CalendarDates.key(day)}',
                ),
                headline: 'Nothing on this day',
                buttonKey: const ValueKey('calendar_month_day_add'),
                onAdd: onAdd,
              ),
            ),
          ),
      ],
    );
  }
}
