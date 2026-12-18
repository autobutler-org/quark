import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';
import 'quark_reading_streak_tile/streak_metric.dart';

/// A reading streak card showing the reader's consecutive days in a row
/// ([currentDays]) beside their all-time longest run ([longestDays]) (#4918).
///
/// Key prefixes: `reading_streak_tile` on the card, `reading_streak_current`
/// on the current streak figure, and `reading_streak_longest` on the longest
/// streak figure.
///
/// ```dart
/// const QuarkReadingStreakTile(
///   currentDays: 5,
///   longestDays: 14,
/// );
/// ```
class QuarkReadingStreakTile extends StatelessWidget {
  /// Shows [currentDays] in a row and [longestDays] longest streak.
  const QuarkReadingStreakTile({
    required this.currentDays,
    required this.longestDays,
    this.title = 'Streak',
    super.key,
  });

  /// Consecutive days with reading ending today or yesterday.
  final int currentDays;

  /// Longest consecutive run of reading days across all recorded history.
  final int longestDays;

  /// The card heading, `Streak` by default.
  final String title;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return DecoratedBox(
      key: const ValueKey('reading_streak_tile'),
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
            Row(
              spacing: tokens.spacingSm,
              children: [
                Icon(
                  QuarkIcons.today_outlined,
                  size: 20,
                  color: tokens.secondaryForeground,
                ),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      title,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: tokens.cardForeground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(height: tokens.spacingMd),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: StreakMetric(
                      days: currentDays,
                      label: 'In a row',
                      valueKey: const ValueKey('reading_streak_current'),
                    ),
                  ),
                  VerticalDivider(
                    width: tokens.spacingLg,
                    thickness: 1,
                    color: tokens.border,
                  ),
                  Expanded(
                    child: StreakMetric(
                      days: longestDays,
                      label: 'Longest',
                      valueKey: const ValueKey('reading_streak_longest'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
