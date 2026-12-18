import 'package:material_ui/material_ui.dart';

import '../models/quark_update_status.dart';
import '../theme/quark_tokens.dart';
import 'quark_update_activity_list/quark_update_activity_row.dart';

/// Displays recent automatic and manual update checks in plain language inside
/// a card, or a quiet empty message when no checks have run yet.
///
/// Data in, callbacks out: the caller supplies [items] already formatted for
/// display.
///
/// Key prefixes: `updates_activity_list`, `updates_activity_empty`, and per
/// entry `update_activity_<id>`.
///
/// ```dart
/// QuarkUpdateActivityList(
///   items: controller.activityItems,
/// );
/// ```
class QuarkUpdateActivityList extends StatelessWidget {
  /// Creates a recent update activity list for [items].
  const QuarkUpdateActivityList({required this.items, super.key});

  /// Recent update checks, newest first.
  final List<QuarkUpdateActivityItem> items;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

    if (items.isEmpty) {
      return Card(
        key: const ValueKey('updates_activity_list'),
        margin: EdgeInsets.zero,
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingMd),
          child: Text(
            'No update checks yet.',
            key: const ValueKey('updates_activity_empty'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: tokens.secondaryForeground,
            ),
          ),
        ),
      );
    }

    return Card(
      key: const ValueKey('updates_activity_list'),
      margin: EdgeInsets.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) Divider(height: 1, color: tokens.border),
            QuarkUpdateActivityRow(item: items[i]),
          ],
        ],
      ),
    );
  }
}
