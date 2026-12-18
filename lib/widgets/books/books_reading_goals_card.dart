import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Card on the Books Insights tab showing the reader's optional daily and
/// yearly reading goals (#4919).
///
/// Both goals start off. When a daily goal is set, today's
/// [QuarkReadingGoalRing] fills as the reader reads and shows a small, quiet
/// acknowledgment once reached. When a yearly goal is set, it shows
/// `"X of Y books"` with a determinate progress bar.
///
/// Key prefixes: `books_reading_goals_card` on the card,
/// `books_insights_edit_goals` on the Set/Edit button,
/// `reading_daily_goal_summary` on today's text readout,
/// `reading_daily_goal_reached` on the quiet daily-goal acknowledgment,
/// `reading_yearly_goal_summary` on the `"X of Y books"` readout, and
/// `reading_yearly_goal_progress` on the yearly progress bar.
class BooksReadingGoalsCard extends StatelessWidget {
  /// Creates the reading goals card.
  const BooksReadingGoalsCard({
    required this.todayMinutes,
    required this.dailyGoalMinutes,
    required this.dailyGoalReached,
    required this.finishedThisYearCount,
    required this.yearlyGoalBooks,
    required this.onEditGoals,
    this.isBusy = false,
    super.key,
  });

  /// Whole minutes read today.
  final int todayMinutes;

  /// Optional daily reading goal in minutes; `null` when off.
  final int? dailyGoalMinutes;

  /// Whether today's reading has met or exceeded [dailyGoalMinutes].
  final bool dailyGoalReached;

  /// Number of books finished during the current calendar year.
  final int finishedThisYearCount;

  /// Optional yearly reading goal in books; `null` when off.
  final int? yearlyGoalBooks;

  /// Opens the dialog to set, edit, or clear reading goals.
  final VoidCallback onEditGoals;

  /// Disables the edit button while a save is in flight.
  final bool isBusy;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final daily = dailyGoalMinutes;
    final yearly = yearlyGoalBooks;
    final hasAny = daily != null || yearly != null;
    final yearlyLabel = yearly == null
        ? null
        : '$finishedThisYearCount of $yearly '
              '${yearly == 1 ? 'book' : 'books'}';

    return DecoratedBox(
      key: const ValueKey('books_reading_goals_card'),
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
                    'Reading goals',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: tokens.cardForeground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton(
                  key: const ValueKey('books_insights_edit_goals'),
                  onPressed: isBusy ? null : onEditGoals,
                  child: Text(hasAny ? 'Edit' : 'Set goals'),
                ),
              ],
            ),
            if (!hasAny) ...[
              SizedBox(height: tokens.spacingXs),
              Text(
                'Goals are off. Set a daily minutes goal or a yearly books '
                'goal if you want one.',
                style: Theme.of(
                  context,
                ).textTheme.bodyMedium?.copyWith(color: tokens.mutedForeground),
              ),
            ],
            if (daily != null) ...[
              SizedBox(height: tokens.spacingSm),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                spacing: tokens.spacingMd,
                children: [
                  QuarkReadingGoalRing(
                    completedMinutes: todayMinutes,
                    goalMinutes: daily,
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      spacing: tokens.spacingXs,
                      children: [
                        Text(
                          'Today',
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(
                                color: tokens.cardForeground,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                        Text(
                          '$todayMinutes of $daily min',
                          key: const ValueKey('reading_daily_goal_summary'),
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: tokens.secondaryForeground),
                        ),
                        if (dailyGoalReached)
                          Row(
                            key: const ValueKey('reading_daily_goal_reached'),
                            mainAxisSize: MainAxisSize.min,
                            spacing: tokens.spacingXs,
                            children: [
                              Icon(
                                QuarkIcons.check_circle_outline,
                                size: 16,
                                color: tokens.success,
                              ),
                              Flexible(
                                child: Text(
                                  'Daily goal reached.',
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(
                                        color: tokens.success,
                                        fontWeight: FontWeight.w500,
                                      ),
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
            if (daily != null && yearly != null) ...[
              SizedBox(height: tokens.spacingMd),
              Divider(height: 1, color: tokens.border),
            ],
            if (yearly != null && yearlyLabel != null) ...[
              SizedBox(height: tokens.spacingMd),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingXs,
                children: [
                  Text(
                    'This year',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: tokens.cardForeground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    yearlyLabel,
                    key: const ValueKey('reading_yearly_goal_summary'),
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: tokens.secondaryForeground,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
              SizedBox(height: tokens.spacingSm),
              LinearProgressIndicator(
                key: const ValueKey('reading_yearly_goal_progress'),
                value: (finishedThisYearCount / yearly).clamp(0.0, 1.0),
                minHeight: 6,
                borderRadius: BorderRadius.circular(tokens.radiusSm),
                backgroundColor: tokens.border,
                color: finishedThisYearCount >= yearly
                    ? tokens.success
                    : tokens.primary,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
