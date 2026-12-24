import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/backup_status_not_yet_item.dart';
import '../theme/quark_tokens.dart';

/// Displays the list of photos and videos not yet safely stored on the Quark,
/// with a plain-English reason per item (such as `"Waiting for Wi-Fi"` or
/// `"File changed since upload"`) and per-item or batch retry callbacks
/// (#3701).
///
/// Key prefixes: `backup_status_not_yet_list` on the container,
/// `backup_status_not_yet_empty` on the empty message,
/// `backup_status_not_yet_retry_all` on Retry all,
/// `backup_status_not_yet_item_<id>` on each row,
/// `backup_status_not_yet_reason_<id>` on each item's reason text, and
/// `backup_status_not_yet_retry_<id>` on each item's Retry button.
///
/// ```dart
/// BackupStatusNotYetList(
///   items: const [
///     BackupStatusNotYetItem(
///       id: 'asset-1',
///       title: 'IMG_4812.HEIC',
///       reason: 'Waiting for Wi-Fi',
///       libraryName: 'Personal library',
///     ),
///   ],
///   onRetryItem: (id) {},
///   onRetryAll: () {},
/// );
/// ```
class BackupStatusNotYetList extends StatelessWidget {
  /// Creates a not-yet items list.
  const BackupStatusNotYetList({
    required this.items,
    this.title = 'Not yet on your Quark',
    this.emptyMessage = 'Every photo in this view is safe on your Quark.',
    this.onRetryItem,
    this.onRetryAll,
    super.key,
  });

  /// Items not yet safe on the Quark, each carrying a plain-English reason.
  final List<BackupStatusNotYetItem> items;

  /// Section heading shown above the rows.
  final String title;

  /// Plain-English copy shown when [items] is empty.
  final String emptyMessage;

  /// Called with an item's id when its inline **Retry** button is tapped.
  final ValueChanged<String>? onRetryItem;

  /// Called when **Retry all** is tapped. Null hides the button.
  final VoidCallback? onRetryAll;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final hasRetryable = items.any((item) => item.canRetry && !item.isRetrying);

    return Container(
      key: const ValueKey('backup_status_not_yet_list'),
      padding: EdgeInsets.all(tokens.spacingMd),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: tokens.spacingSm,
        children: [
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingXs,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: tokens.foreground,
                ),
              ),
              if (onRetryAll != null && hasRetryable)
                OutlinedButton(
                  key: const ValueKey('backup_status_not_yet_retry_all'),
                  onPressed: onRetryAll,
                  child: const Text('Retry all'),
                ),
            ],
          ),
          if (items.isEmpty)
            Text(
              emptyMessage,
              key: const ValueKey('backup_status_not_yet_empty'),
              style: TextStyle(color: tokens.mutedForeground),
            )
          else
            for (final item in items)
              Container(
                key: ValueKey('backup_status_not_yet_item_${item.id}'),
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.spacingSm,
                  vertical: tokens.spacingSm,
                ),
                decoration: BoxDecoration(
                  color: tokens.background,
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                  border: Border.all(color: tokens.border),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  spacing: tokens.spacingSm,
                  children: [
                    Icon(
                      QuarkIcons.backup_outlined,
                      size: 18,
                      color: tokens.warning,
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 2,
                        children: [
                          Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: tokens.foreground,
                            ),
                          ),
                          Text(
                            item.libraryName == null ||
                                    item.libraryName!.isEmpty
                                ? item.reason
                                : '${item.reason} · ${item.libraryName}',
                            key: ValueKey(
                              'backup_status_not_yet_reason_${item.id}',
                            ),
                            style: TextStyle(
                              fontSize: 13,
                              color: tokens.mutedForeground,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (item.isRetrying)
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 8),
                        child: QuarkLoader(size: 18),
                      )
                    else if (item.canRetry && onRetryItem != null)
                      TextButton(
                        key: ValueKey('backup_status_not_yet_retry_${item.id}'),
                        onPressed: () => onRetryItem!(item.id),
                        child: const Text('Retry'),
                      ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}
