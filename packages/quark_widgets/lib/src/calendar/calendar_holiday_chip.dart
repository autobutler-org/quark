import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/calendar_holiday_item.dart';
import '../theme/quark_tokens.dart';
import 'calendar_event_chip.dart';

/// A quiet read-only pill for a public holiday or observance (#4887).
///
/// Drawn in its own outlined style using `QuarkTokens.holidaySurface`,
/// `QuarkTokens.holidayBorder`, and `QuarkTokens.holidayForeground` so it
/// never borrows a person's calendar color or competes with solid household
/// event bars. Follows `CalendarEventChip.barHeightOf` for large system text
/// and pads to a 48dp touch target on touch platforms when [onTap] is set.
///
/// Screen readers hear `"<Title>, public holiday"` (or `"<Title>,
/// observance"`), never `"<Title>, all day"`.
///
/// Key prefixes: `calendar_holiday_<holiday.key>` on the pill.
///
/// ```dart
/// CalendarHolidayChip(
///   holiday: CalendarHolidayItem(
///     date: DateTime(2026, 11, 26),
///     title: 'Thanksgiving Day',
///     source: 'United States',
///   ),
///   onTap: () => openHoliday(holiday),
/// );
/// ```
class CalendarHolidayChip extends StatelessWidget {
  /// Creates a quiet outlined pill for [holiday].
  const CalendarHolidayChip({
    required this.holiday,
    this.dense = false,
    this.showIcon = true,
    this.onTap,
    super.key,
  });

  /// The holiday occurrence to show.
  final CalendarHolidayItem holiday;

  /// Whether to draw the compact phone-column size.
  final bool dense;

  /// Whether to show the subtle calendar glyph before the title.
  final bool showIcon;

  /// Called when the chip is tapped to open its read-only details. Null leaves
  /// it inert (for example, inside a touch-platform month cell where the cell
  /// itself is the tap target).
  final VoidCallback? onTap;

  static const double _fontSize = 11.5;
  static const double _denseFontSize = 10.5;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final fontSize = dense ? _denseFontSize : _fontSize;
    final radius = BorderRadius.circular(tokens.radiusSm);
    final barHeight = CalendarEventChip.barHeightOf(context, dense: dense);
    final margin = onTap != null && wantsTouchTargets(context)
        ? math.max(0.0, (kMinInteractiveDimension - barHeight) / 2)
        : 0.0;

    return Semantics(
      button: onTap != null,
      label: '${holiday.title}, ${holiday.kindLabel.toLowerCase()}',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          key: ValueKey('calendar_holiday_${holiday.key}'),
          onTap: onTap,
          borderRadius: radius,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: margin),
            child: Ink(
              height: barHeight,
              decoration: BoxDecoration(
                color: tokens.holidaySurface,
                border: Border.all(color: tokens.holidayBorder),
                borderRadius: radius,
              ),
              padding: EdgeInsets.symmetric(horizontal: dense ? 3 : 6),
              child: Row(
                children: [
                  if (showIcon && !dense) ...[
                    Icon(
                      QuarkIcons.calendar_today_outlined,
                      size: 11,
                      color: tokens.holidayForeground,
                    ),
                    const SizedBox(width: 5),
                  ],
                  Expanded(
                    child: Text(
                      holiday.title,
                      maxLines: 1,
                      softWrap: false,
                      overflow: dense
                          ? TextOverflow.clip
                          : TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: fontSize,
                        fontWeight: FontWeight.w400,
                        color: tokens.holidayForeground,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
