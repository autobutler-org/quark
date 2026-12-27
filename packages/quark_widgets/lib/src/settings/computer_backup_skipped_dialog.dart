import 'package:material_ui/material_ui.dart';

import '../models/computer_backup_skipped_item.dart';
import '../theme/quark_tokens.dart';

/// Lists files of a computer's backup that need the person, each with where it
/// is and why: those that were not copied (#5574), or those deleted on the
/// Quark (#5579).
///
/// [total] is how many there were. When it is more than [items] holds, a line
/// says how many are not listed. It does not close itself: [onClose] fires,
/// and the caller that pushed it pops it.
///
/// Key prefixes: `computer_backup_skipped_list` on the list,
/// `computer_backup_skipped_retry_<path>` on a file's own button,
/// `computer_backup_skipped_retry` on the one for all of them and
/// `computer_backup_skipped_close` on Close.
///
/// ```dart
/// ComputerBackupSkippedDialog(
///   items: items,
///   total: run.notCopied,
///   onRetry: retryAll,
///   onClose: () => Navigator.of(context).pop(),
/// );
/// ```
class ComputerBackupSkippedDialog extends StatelessWidget {
  /// Creates the dialog listing [items].
  const ComputerBackupSkippedDialog({
    required this.items,
    required this.total,
    required this.onClose,
    this.title = 'Files that were not copied',
    this.onRetry,
    this.retryLabel = 'Retry',
    this.onRetryItem,
    this.retryItemLabel = 'Retry',
    super.key,
  });

  /// The files.
  final List<ComputerBackupSkippedItem> items;

  /// How many files there are, listed here or not.
  final int total;

  /// What the files have in common.
  final String title;

  /// Called by [retryLabel], which tries every file here again. Null leaves it
  /// out.
  final VoidCallback? onRetry;

  /// The label of the button for every file.
  final String retryLabel;

  /// Called with a file's path by its own [retryItemLabel]. Null leaves those
  /// out.
  final ValueChanged<String>? onRetryItem;

  /// The label of each file's own button.
  final String retryItemLabel;

  /// Called by Close.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final small = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground);
    final onRetryItem = this.onRetryItem;
    final unlisted = total - items.length;

    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 480,
        // Not a ListView: Material's dialog measures its content before laying
        // it out, and a viewport cannot be measured.
        child: SingleChildScrollView(
          key: const ValueKey('computer_backup_skipped_list'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: tokens.spacingMd,
            children: [
              for (final item in items)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.name,
                      style: const TextStyle(fontWeight: FontWeight.w500),
                    ),
                    Text(item.reason),
                    Text(item.path, style: small),
                    if (onRetryItem != null)
                      TextButton(
                        key: ValueKey(
                          'computer_backup_skipped_retry_${item.path}',
                        ),
                        onPressed: () => onRetryItem(item.path),
                        child: Text(retryItemLabel),
                      ),
                  ],
                ),
              if (unlisted > 0) Text('And $unlisted more.', style: small),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('computer_backup_skipped_close'),
          onPressed: onClose,
          child: const Text('Close'),
        ),
        if (onRetry != null)
          TextButton(
            key: const ValueKey('computer_backup_skipped_retry'),
            onPressed: onRetry,
            child: Text(retryLabel),
          ),
      ],
    );
  }
}
