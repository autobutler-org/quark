import 'package:material_ui/material_ui.dart';

import '../models/phone_backup_failure_item.dart';
import '../theme/quark_tokens.dart';
import 'phone_backup_failure_list/phone_backup_failure_row.dart';

/// The photos and videos a phone could not back up (#4166), each with its
/// thumbnail, its name, why it failed and Retry, under a heading that counts
/// them beside Retry all.
///
/// A column, not a scrolling list: the caller puts it in its page's scroll
/// view. It takes no room when [failures] is empty. The caller words each
/// reason and decides what a retry does; [isRetrying] disables every Retry
/// while one is going.
///
/// Key prefixes: `phone_backup_failures` on the list,
/// `phone_backup_retry_all` on Retry all, `phone_backup_failure_<id>` on
/// each row and `phone_backup_retry_<id>` on its Retry.
///
/// ```dart
/// PhoneBackupFailureList(
///   failures: items,
///   thumbnailBuilder: (context, item) => PhoneThumbnail(id: item.id),
///   onRetry: (id) => controller.retry([id]),
///   onRetryAll: controller.retryAll,
///   isRetrying: controller.isRunning,
/// );
/// ```
class PhoneBackupFailureList extends StatelessWidget {
  /// Creates the list.
  const PhoneBackupFailureList({
    required this.failures,
    required this.thumbnailBuilder,
    this.onRetry,
    this.onRetryAll,
    this.isRetrying = false,
    super.key,
  });

  /// The items that could not be backed up.
  final List<PhoneBackupFailureItem> failures;

  /// Builds an item's picture, drawn in a 48dp square.
  final Widget Function(BuildContext context, PhoneBackupFailureItem item)
  thumbnailBuilder;

  /// Called by an item's Retry with its id. Null disables every Retry.
  final ValueChanged<String>? onRetry;

  /// Called by Retry all. Null disables it.
  final VoidCallback? onRetryAll;

  /// Whether a retry is going, which disables every button.
  final bool isRetrying;

  @override
  Widget build(BuildContext context) {
    if (failures.isEmpty) return const SizedBox.shrink();
    final tokens = QuarkTokens.of(context);
    final onRetry = isRetrying ? null : this.onRetry;
    final count = failures.length;

    return Column(
      key: const ValueKey('phone_backup_failures'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          spacing: tokens.spacingSm,
          children: [
            Expanded(
              child: Text(
                count == 1
                    ? "1 item couldn't be backed up"
                    : "$count items couldn't be backed up",
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: tokens.foreground,
                ),
              ),
            ),
            OutlinedButton(
              key: const ValueKey('phone_backup_retry_all'),
              onPressed: isRetrying ? null : onRetryAll,
              child: const Text('Retry all'),
            ),
          ],
        ),
        SizedBox(height: tokens.spacingSm),
        for (final failure in failures)
          PhoneBackupFailureRow(
            key: ValueKey('phone_backup_failure_${failure.id}'),
            failure: failure,
            thumbnail: thumbnailBuilder(context, failure),
            onRetry: onRetry == null ? null : () => onRetry(failure.id),
          ),
      ],
    );
  }
}
