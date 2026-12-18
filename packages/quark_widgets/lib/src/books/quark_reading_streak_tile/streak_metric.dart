import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One numeric streak figure inside `QuarkReadingStreakTile` (#4918): the day
/// count in display type above its short caption.
class StreakMetric extends StatelessWidget {
  /// Shows [days] formatted as `1 day` or `<n> days` above [label].
  const StreakMetric({
    required this.days,
    required this.label,
    required this.valueKey,
    super.key,
  });

  /// Number of consecutive days.
  final int days;

  /// Short caption under the count, e.g. `In a row` or `Longest`.
  final String label;

  /// Key placed on the day-count text for tests and Probe scripts.
  final Key valueKey;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final count = days < 0 ? 0 : days;
    final countText = count == 1 ? '1 day' : '$count days';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          countText,
          key: valueKey,
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
            color: tokens.cardForeground,
            fontWeight: FontWeight.w700,
          ),
        ),
        SizedBox(height: tokens.spacingXs),
        Text(
          label,
          style: TextStyle(fontSize: 13, color: tokens.secondaryForeground),
        ),
      ],
    );
  }
}
