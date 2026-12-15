import 'package:material_ui/material_ui.dart';

import '../core/quark_info_note.dart';
import '../core/quark_loader.dart';
import '../models/phone_backup_pending_item.dart';
import '../theme/quark_tokens.dart';
import 'phone_backup_pending_grid/phone_backup_pending_tile.dart';

/// The photos and videos on a phone that are not on the Quark yet (#4452),
/// as a grid of the phone's own thumbnails, each over its state: waiting,
/// uploading, waiting on iCloud, or why it failed. A tap on a failed item
/// retries it, and Back up now sends them all.
///
/// It scrolls on its own and builds tiles lazily, so the caller gives it the
/// rest of the page. Above the grid sit the caller's [title], Back up now,
/// an optional [note] (that the phone let the app see only some photos, say)
/// and an optional [error]. With no [items] it shows [emptyMessage] instead
/// of the grid, and while [isLoading] with no items, a loader.
///
/// Key prefixes: `phone_backup_pending_grid` on the scroll view,
/// `phone_backup_pending_back_up_now` on Back up now,
/// `phone_backup_pending_empty` on the empty message,
/// `phone_backup_pending_error` on the error and `phone_backup_pending_<id>`
/// on each tile.
///
/// ```dart
/// PhoneBackupPendingGrid(
///   title: '12 not on the Quark yet',
///   items: items,
///   thumbnailBuilder: (context, item) => PhoneThumbnail(id: item.id),
///   emptyMessage: 'Everything on this phone is on your Quark.',
///   onBackUpNow: controller.backUpPending,
///   onRetry: (id) => controller.retry([id]),
///   isRunning: controller.isRunning,
/// );
/// ```
class PhoneBackupPendingGrid extends StatelessWidget {
  /// Creates the grid.
  const PhoneBackupPendingGrid({
    required this.title,
    required this.items,
    required this.thumbnailBuilder,
    required this.emptyMessage,
    this.note,
    this.error,
    this.onBackUpNow,
    this.onRetry,
    this.isRunning = false,
    this.isLoading = false,
    super.key,
  });

  /// The heading above the grid, usually how many items there are.
  final String title;

  /// The items not on the Quark yet, in the order to show them.
  final List<PhoneBackupPendingItem> items;

  /// Builds an item's picture, drawn in a square.
  final Widget Function(BuildContext context, PhoneBackupPendingItem item)
  thumbnailBuilder;

  /// The full sentence shown when [items] is empty.
  final String emptyMessage;

  /// An explanation above the grid, null for none.
  final String? note;

  /// A user-facing error above the grid, null for none.
  final String? error;

  /// Called by Back up now. Null disables it.
  final VoidCallback? onBackUpNow;

  /// Called with a failed item's id when it is tapped. Null leaves every
  /// tile inert.
  final ValueChanged<String>? onRetry;

  /// Whether a backup is going, which disables Back up now and every retry.
  final bool isRunning;

  /// Whether the phone's library is being read.
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onRetry = isRunning ? null : this.onRetry;
    final note = this.note;
    final error = this.error;
    final padding = EdgeInsets.symmetric(horizontal: tokens.spacingMd);

    return CustomScrollView(
      key: const ValueKey('phone_backup_pending_grid'),
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverPadding(
          padding: padding.copyWith(top: tokens.spacingMd),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: tokens.spacingSm,
              children: [
                if (note != null) QuarkInfoNote(text: note),
                if (error != null)
                  Text(
                    error,
                    key: const ValueKey('phone_backup_pending_error'),
                    style: TextStyle(fontSize: 13, color: tokens.error),
                  ),
                if (items.isNotEmpty)
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: tokens.spacingSm,
                    runSpacing: tokens.spacingSm,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: tokens.foreground,
                        ),
                      ),
                      FilledButton(
                        key: const ValueKey('phone_backup_pending_back_up_now'),
                        onPressed: isRunning ? null : onBackUpNow,
                        child: const Text('Back up now'),
                      ),
                    ],
                  ),
                SizedBox(height: tokens.spacingXs),
              ],
            ),
          ),
        ),
        if (items.isEmpty)
          SliverPadding(
            padding: padding.copyWith(bottom: tokens.spacingMd),
            sliver: SliverToBoxAdapter(
              child: isLoading
                  ? const Center(child: QuarkLoader(size: 20))
                  : Text(
                      emptyMessage,
                      key: const ValueKey('phone_backup_pending_empty'),
                      style: TextStyle(color: tokens.foreground),
                    ),
            ),
          )
        else
          SliverPadding(
            padding: padding.copyWith(bottom: tokens.spacingMd),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 128,
                mainAxisExtent: 156,
                crossAxisSpacing: tokens.spacingSm,
                mainAxisSpacing: tokens.spacingSm,
              ),
              itemCount: items.length,
              itemBuilder: (context, index) {
                final item = items[index];
                return PhoneBackupPendingTile(
                  key: ValueKey('phone_backup_pending_${item.id}'),
                  item: item,
                  thumbnail: thumbnailBuilder(context, item),
                  onRetry: onRetry == null ? null : () => onRetry(item.id),
                );
              },
            ),
          ),
      ],
    );
  }
}
