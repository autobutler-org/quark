import 'package:material_ui/material_ui.dart';

import '../../models/phone_backup_failure_item.dart';
import '../../theme/quark_tokens.dart';

/// One item a `PhoneBackupFailureList` lists: its thumbnail, its name over
/// why it failed, and Retry.
///
/// Key prefixes: `phone_backup_failure_<id>` on the row and
/// `phone_backup_retry_<id>` on Retry.
///
/// ```dart
/// PhoneBackupFailureRow(
///   failure: failure,
///   thumbnail: thumbnailBuilder(context, failure),
///   onRetry: () => controller.retry([failure.id]),
/// );
/// ```
class PhoneBackupFailureRow extends StatelessWidget {
  /// Creates the row for [failure].
  const PhoneBackupFailureRow({
    required this.failure,
    required this.thumbnail,
    this.onRetry,
    super.key,
  });

  /// The item that could not be backed up.
  final PhoneBackupFailureItem failure;

  /// The item's picture, drawn in a square at the start of the row.
  final Widget thumbnail;

  /// Called by Retry. Null disables it.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);

    return Padding(
      key: key == null ? ValueKey('phone_backup_failure_${failure.id}') : null,
      padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
      child: Row(
        spacing: tokens.spacingSm,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(tokens.radiusSm),
            child: SizedBox.square(dimension: 48, child: thumbnail),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  failure.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: tokens.foreground,
                  ),
                ),
                Text(
                  failure.reason,
                  style: TextStyle(fontSize: 12, color: tokens.mutedForeground),
                ),
              ],
            ),
          ),
          TextButton(
            key: ValueKey('phone_backup_retry_${failure.id}'),
            onPressed: onRetry,
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}
