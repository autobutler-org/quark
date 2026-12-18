import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/reading_day_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_reading_week_bars/reading_day_bar.dart';

/// A reader's week of reading as plain vertical bars built from Flutter boxes
/// and theme tokens, headed by [title] and [totalLabel] (#4918).
///
/// Each entry in [days] draws one bar scaled to the busiest day in the list;
/// days with zero minutes draw a flat baseline in `tokens.border`, and active
/// days draw a rounded bar in `tokens.primary`. Nothing animates, so reduced
/// motion needs nothing here.
///
/// Key prefixes: `reading_week_bars` on the card, `reading_week_total` on the
/// weekly total label, `reading_week_bar_<key>` on each day's column, and
/// `reading_week_bar_fill_<key>` on each bar box.
///
/// ```dart
/// QuarkReadingWeekBars(
///   days: const [
///     ReadingDayItem(key: '2026-12-10', label: 'Thu', minutes: 20),
///     ReadingDayItem(key: '2026-12-11', label: 'Fri', minutes: 45),
///     ReadingDayItem(key: '2026-12-12', label: 'Sat', minutes: 0),
///     ReadingDayItem(key: '2026-12-13', label: 'Sun', minutes: 35, isToday: true),
///   ],
///   totalLabel: '1h 40m',
/// );
/// ```
class QuarkReadingWeekBars extends StatelessWidget {
  /// Shows [days] as vertical bars with [totalLabel] in the header.
  const QuarkReadingWeekBars({
    required this.days,
    required this.totalLabel,
    this.title = 'This week',
    this.barMaxHeight = 120,
    super.key,
  });

  /// The days to plot, in display order (oldest to newest).
  final List<ReadingDayItem> days;

  /// Formatted total reading time for the week, e.g. `3h 15m` or `0 min`.
  final String totalLabel;

  /// The card heading, `This week` by default.
  final String title;

  /// Maximum bar height in logical pixels.
  final double barMaxHeight;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final maxMinutes = days.fold<int>(
      0,
      (peak, day) => math.max(peak, day.minutes),
    );
    return DecoratedBox(
      key: const ValueKey('reading_week_bars'),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border.all(color: tokens.border),
        borderRadius: BorderRadius.circular(tokens.radiusLg),
      ),
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingXs,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: tokens.cardForeground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  totalLabel,
                  key: const ValueKey('reading_week_total'),
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: tokens.secondaryForeground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            if (days.isNotEmpty) ...[
              SizedBox(height: tokens.spacingMd),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                spacing: tokens.spacingXs,
                children: [
                  for (final day in days)
                    Expanded(
                      child: ReadingDayBar(
                        day: day,
                        maxMinutes: maxMinutes,
                        barMaxHeight: barMaxHeight,
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
