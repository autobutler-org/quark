import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/calendar_holiday_search_item.dart';
import '../../theme/quark_tokens.dart';
import '../calendar_labels.dart';

/// The quiet **Holidays** group inside `CalendarSearchResults` (#4887), placed
/// below **Coming up** and above **Earlier**.
///
/// Key prefixes: `calendar_search_holidays` on the section heading and
/// `calendar_search_holiday_<item.key>` on each holiday row.
class CalendarSearchHolidaySection extends StatelessWidget {
  /// Creates the Holidays section with [items].
  const CalendarSearchHolidaySection({
    required this.items,
    required this.compact,
    this.onHolidayTap,
    super.key,
  });

  /// Matching deduplicated holidays in display order.
  final List<CalendarHolidaySearchItem> items;

  /// Whether the list is in its edge-to-edge phone layout.
  final bool compact;

  /// Called with the holiday whose row was tapped.
  final ValueChanged<CalendarHolidaySearchItem>? onHolidayTap;

  String _dateSubtitle(CalendarHolidaySearchItem item) {
    final next = item.nextDate;
    final prev = item.previousDate;
    if (next != null) {
      return '${CalendarLabels.dayShort(next)}, ${next.year} · ${item.source}';
    }
    if (prev != null) {
      return '${CalendarLabels.dayShort(prev)}, ${prev.year} · ${item.source}';
    }
    return item.source;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            compact ? 16 : 4,
            compact ? 14 : 0,
            16,
            compact ? 6 : 8,
          ),
          child: Text(
            'Holidays',
            key: const ValueKey('calendar_search_holidays'),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: tokens.secondaryForeground,
            ),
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
                ? Border.symmetric(horizontal: BorderSide(color: tokens.border))
                : Border.all(color: tokens.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (final (index, item) in items.indexed) ...[
                if (index > 0) Divider(height: 1, color: tokens.border),
                Semantics(
                  button: onHolidayTap != null,
                  label:
                      '${item.title}, ${item.kindLabel.toLowerCase()}, ${_dateSubtitle(item)}',
                  excludeSemantics: true,
                  onTap: onHolidayTap == null
                      ? null
                      : () => onHolidayTap!(item),
                  child: InkWell(
                    mouseCursor: WidgetStateMouseCursor.clickable,
                    key: ValueKey('calendar_search_holiday_${item.key}'),
                    onTap: onHolidayTap == null
                        ? null
                        : () => onHolidayTap!(item),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.spacingMd,
                        vertical: tokens.spacingSm + 2,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: tokens.holidaySurface,
                              border: Border.all(color: tokens.holidayBorder),
                              borderRadius: BorderRadius.circular(
                                tokens.radiusSm,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              QuarkIcons.calendar_today_outlined,
                              size: 14,
                              color: tokens.holidayForeground,
                            ),
                          ),
                          SizedBox(width: tokens.spacingSm + 4),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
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
                                const SizedBox(height: 2),
                                Text(
                                  _dateSubtitle(item),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: tokens.holidayForeground,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
