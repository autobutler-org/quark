import 'package:material_ui/material_ui.dart';

import '../../core/quark_tappable.dart';
import '../../models/phone_backup_pending_item.dart';
import '../../theme/quark_tokens.dart';

/// One item a `PhoneBackupPendingGrid` shows: its thumbnail over its state.
/// A failed item paints its state in the error color, and a tap on it
/// retries it.
///
/// Key prefix: `phone_backup_pending_<id>` on the tile.
///
/// ```dart
/// PhoneBackupPendingTile(
///   item: item,
///   thumbnail: thumbnailBuilder(context, item),
///   onRetry: () => controller.retry([item.id]),
/// );
/// ```
class PhoneBackupPendingTile extends StatelessWidget {
  /// Creates the tile for [item].
  const PhoneBackupPendingTile({
    required this.item,
    required this.thumbnail,
    this.onRetry,
    super.key,
  });

  /// The item not on the Quark yet.
  final PhoneBackupPendingItem item;

  /// The item's picture, filling the square above its state.
  final Widget thumbnail;

  /// Called by a tap on a failed item. Null, or an item that has not
  /// failed, leaves the tile inert.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onTap = item.isFailed ? onRetry : null;
    return Semantics(
      key: key == null ? ValueKey('phone_backup_pending_${item.id}') : null,
      button: onTap != null,
      label: item.state,
      onTap: onTap,
      excludeSemantics: true,
      child: QuarkTappable(
        onTap: onTap,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: tokens.spacingXs,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(tokens.radiusSm),
                child: thumbnail,
              ),
            ),
            Text(
              item.state,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: item.isFailed ? tokens.error : tokens.mutedForeground,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
