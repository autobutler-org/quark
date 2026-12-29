import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import '../../theme/reduce_motion.dart';
import '../album_tree_tile/album_drop_target.dart';

/// A row of an `AlbumSidebar` that shows a view of the library rather than an
/// album: "All photos", "Recently added", "Recently deleted".
///
/// Drawn like a root `AlbumTreeTile`, with a blank where the chevron would be
/// so the glyphs line up, but it is not an album: no long press, no menu, no
/// children. A [count] shows at the end the way an album's does.
///
/// Key prefix: [rowKey] on the row; `AlbumSidebar` passes
/// `album_sidebar_all_photos` and `album_sidebar_<SmartAlbum.id>`.
///
/// ```dart
/// AlbumSidebarViewTile(
///   rowKey: const ValueKey('album_sidebar_all_photos'),
///   icon: QuarkIcons.photo_library,
///   label: 'All photos',
///   isSelected: controller.selectedAlbumId == null,
///   onTap: controller.showAllPhotos,
/// );
/// ```
class AlbumSidebarViewTile extends StatelessWidget {
  /// Creates the row.
  const AlbumSidebarViewTile({
    required this.rowKey,
    required this.icon,
    required this.label,
    required this.isSelected,
    required this.onTap,
    this.count,
    this.isFaded = false,
    super.key,
  });

  /// The key on the tappable row, for tests and `.probe` scripts.
  final Key rowKey;

  /// The row's glyph.
  final IconData icon;

  /// The row's name.
  final String label;

  /// Whether to draw the row as selected.
  final bool isSelected;

  /// Called when the row is tapped.
  final VoidCallback onTap;

  /// How many photos the view holds, or null to show none. Zero shows none
  /// either, the way an empty album's row does.
  final int? count;

  /// Whether the row fades, while photos it cannot take are being carried.
  final bool isFaded;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final tokens = QuarkTokens.of(context);
    final radius = BorderRadius.circular(tokens.radiusMd);
    final count = this.count;

    return AnimatedOpacity(
      duration: reduceMotionOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 150),
      opacity: isFaded ? AlbumDropTarget.fadedOpacity : 1,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        key: rowKey,
        onTap: onTap,
        borderRadius: radius,
        child: Container(
          decoration: BoxDecoration(
            color: isSelected
                ? colorScheme.primary.withValues(alpha: 0.12)
                : Colors.transparent,
            borderRadius: radius,
          ),
          // As tall as an album row, and indented past the same 48dp chevron
          // gutter, so the icon lines up with the albums' below it.
          constraints: const BoxConstraints(
            minHeight: kMinInteractiveDimension,
          ),
          padding: EdgeInsets.only(right: tokens.spacingSm),
          child: Row(
            children: [
              const SizedBox(width: kMinInteractiveDimension),
              Icon(
                icon,
                size: 16,
                color: isSelected
                    ? colorScheme.primary
                    : colorScheme.onSurfaceVariant,
              ),
              SizedBox(width: tokens.spacingSm),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: isSelected
                        ? FontWeight.w600
                        : FontWeight.normal,
                    color: isSelected
                        ? colorScheme.primary
                        : colorScheme.onSurface,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (count != null && count > 0)
                Text(
                  '$count',
                  style: TextStyle(fontSize: 11, color: tokens.mutedForeground),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
