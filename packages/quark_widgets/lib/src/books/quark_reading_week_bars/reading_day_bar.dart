import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/reading_day_item.dart';
import '../../theme/quark_tokens.dart';

/// One day's vertical bar inside `QuarkReadingWeekBars` (#4918): the minutes
/// read above a plain colored box scaled to [maxMinutes], with the weekday
/// label underneath.
class ReadingDayBar extends StatelessWidget {
  /// Draws the bar for [day] scaled against [maxMinutes] up to [barMaxHeight].
  const ReadingDayBar({
    required this.day,
    required this.maxMinutes,
    required this.barMaxHeight,
    super.key,
  });

  /// The day's label and minutes read.
  final ReadingDayItem day;

  /// Largest minute count in the week; 0 draws every bar at its baseline.
  final int maxMinutes;

  /// Tallest bar height in logical pixels.
  final double barMaxHeight;

  /// Minimum visible height for a non-zero bar, so a short read stays visible.
  static const double minActiveBarHeight = 6;

  /// Flat baseline height when no reading was recorded for the day.
  static const double zeroBarHeight = 2;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final minutes = math.max(0, day.minutes);
    final barHeight = minutes == 0 || maxMinutes <= 0
        ? zeroBarHeight
        : math.max(
            minActiveBarHeight,
            (minutes / maxMinutes).clamp(0.0, 1.0) * barMaxHeight,
          );
    final minuteWord = minutes == 1 ? '1 minute' : '$minutes minutes';
    return Semantics(
      label: '${day.label}: $minuteWord',
      excludeSemantics: true,
      child: Column(
        key: ValueKey('reading_week_bar_${day.key}'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            minutes > 0 ? '${minutes}m' : '',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: day.isToday
                  ? tokens.foreground
                  : tokens.secondaryForeground,
              fontWeight: day.isToday ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
          SizedBox(height: tokens.spacingXs),
          SizedBox(
            height: barMaxHeight,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 32),
                child: SizedBox(
                  width: double.infinity,
                  height: barHeight,
                  child: DecoratedBox(
                    key: ValueKey('reading_week_bar_fill_${day.key}'),
                    decoration: BoxDecoration(
                      color: minutes > 0 ? tokens.primary : tokens.border,
                      borderRadius: BorderRadius.circular(tokens.radiusSm),
                    ),
                  ),
                ),
              ),
            ),
          ),
          SizedBox(height: tokens.spacingXs),
          Text(
            day.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: day.isToday ? tokens.foreground : tokens.mutedForeground,
              fontWeight: day.isToday ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }
}
