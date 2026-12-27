import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import '../calendar_labels.dart';

/// A week column's heading on `CalendarTimeGrid`: the weekday over the date,
/// the date filled with the accent color when it is today. Tapping it opens
/// that day.
///
/// Key prefixes: `calendar_day_header_<yyyy-mm-dd>`, set by the grid.
class TimeGridDayHeader extends StatelessWidget {
  /// Creates the heading for [day].
  const TimeGridDayHeader({
    required this.day,
    required this.isToday,
    this.onTap,
    super.key,
  });

  /// The date the column shows.
  final DateTime day;

  /// Whether [day] is today.
  final bool isToday;

  /// Called when the heading is tapped.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Semantics(
      button: onTap != null,
      label: CalendarLabels.dayTitle(day),
      excludeSemantics: true,
      // Excluding the child's semantics drops its tap too, so the node
      // carries its own, or a screen reader cannot press it (#2603).
      onTap: onTap,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        onTap: onTap,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            spacing: 2,
            children: [
              // A column narrower than large text scales its weekday and date
              // down to fit, rather than clip the one or squeeze the other.
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  CalendarLabels.weekdayShort(day.weekday),
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: isToday
                        ? tokens.primary
                        : tokens.secondaryForeground,
                  ),
                ),
              ),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Container(
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  alignment: Alignment.center,
                  // A circle at the regular size, a pill where large text
                  // outgrows it.
                  decoration: isToday
                      ? ShapeDecoration(
                          color: tokens.primary,
                          shape: const StadiumBorder(),
                        )
                      : null,
                  child: Text(
                    '${day.day}',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
                      color: isToday
                          ? tokens.primaryForeground
                          : tokens.foreground,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
