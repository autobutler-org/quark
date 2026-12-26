import 'package:material_ui/material_ui.dart';

import '../models/computer_backup_skipped_item.dart';
import '../theme/quark_tokens.dart';

/// Lists the files a computer's backup did not copy, each with where it is
/// and why (#5574).
///
/// [total] is how many there were. When it is more than [items] holds, a line
/// says how many are not listed. It does not close itself: [onClose] fires,
/// and the caller that pushed it pops it.
///
/// Key prefixes: `computer_backup_skipped_list` on the list,
/// `computer_backup_skipped_retry` on Retry and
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
    this.onRetry,
    super.key,
  });

  /// The files.
  final List<ComputerBackupSkippedItem> items;

  /// How many files were not copied, listed here or not.
  final int total;

  /// Called by Retry, which tries every file here again. Null leaves it out.
  final VoidCallback? onRetry;

  /// Called by Close.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final small = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground);
    final unlisted = total - items.length;

    return AlertDialog(
      title: const Text('Files that were not copied'),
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
            child: const Text('Retry'),
          ),
      ],
    );
  }
}
