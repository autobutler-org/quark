import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../models/quark_update_status.dart';
import '../../theme/quark_tokens.dart';

/// One row in `QuarkUpdateActivityList`, showing what happened during a past
/// or in-progress update check.
class QuarkUpdateActivityRow extends StatelessWidget {
  /// Creates a row for [item].
  const QuarkUpdateActivityRow({required this.item, super.key});

  /// The activity entry to display.
  final QuarkUpdateActivityItem item;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final accent = switch (item.state) {
      QuarkUpdateState.upToDate => tokens.success,
      QuarkUpdateState.updateReady ||
      QuarkUpdateState.installing => tokens.primary,
      QuarkUpdateState.deferred ||
      QuarkUpdateState.rolledBack => tokens.warning,
      QuarkUpdateState.failed => tokens.error,
      QuarkUpdateState.idle ||
      QuarkUpdateState.unavailable => tokens.secondaryForeground,
    };
    final icon = switch (item.state) {
      QuarkUpdateState.upToDate => QuarkIcons.check_circle_outline,
      QuarkUpdateState.updateReady => QuarkIcons.download_outlined,
      QuarkUpdateState.installing => QuarkIcons.update,
      QuarkUpdateState.deferred => QuarkIcons.schedule_rounded,
      QuarkUpdateState.rolledBack => QuarkIcons.restore,
      QuarkUpdateState.failed => QuarkIcons.error_outline,
      QuarkUpdateState.idle ||
      QuarkUpdateState.unavailable => QuarkIcons.history,
    };

    return Padding(
      key: ValueKey('update_activity_${item.id}'),
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingSm + tokens.spacingXs,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(top: tokens.spacingXs / 2),
            child: item.state == QuarkUpdateState.installing
                ? const QuarkLoader(size: 18)
                : Icon(icon, size: 20, color: accent),
          ),
          SizedBox(width: tokens.spacingSm + tokens.spacingXs),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: tokens.spacingSm,
                  runSpacing: tokens.spacingXs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      item.title,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: tokens.cardForeground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      item.statusLabel,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                if (item.detail != null) ...[
                  SizedBox(height: tokens.spacingXs),
                  Text(
                    item.detail!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: tokens.cardForeground,
                    ),
                  ),
                ],
                SizedBox(height: tokens.spacingXs),
                Text(
                  item.timestampLabel,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.secondaryForeground,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
