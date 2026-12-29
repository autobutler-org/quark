import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/show_quark_menu.dart';
import '../models/album_item.dart';
import '../models/photo_carry.dart';
import '../theme/quark_tokens.dart';
import '../theme/reduce_motion.dart';
import 'album_cover.dart';
import 'album_tree_tile/album_drop_target.dart';

/// One album row, indented by depth, with its expanded sub-albums underneath.
///
/// Expansion is not the tile's to keep: [expandedIds] comes in and
/// [onToggleExpanded] goes out, so a page can expand a branch programmatically
/// and the state survives the list being rebuilt. The tile recurses into
/// [AlbumItem.children], passing every input down, so a whole tree is one
/// widget per root.
///
/// Give it [onMenu] and every row gets a `more_vert` button, and a long press
/// or right-click on the row does the same thing, so a mouse user can find the
/// album's actions as easily as a touch user (#2261, #2262).
///
/// Every row is at least 48dp tall, and the disclosure chevron is a 48dp
/// button a screen reader announces as "Expand" or "Collapse" and the name
/// (#2603, #2605).
///
/// Give it [coverBuilder] and an album with a cover shows it in place of
/// its glyph, at every depth (#4194). A row with a [systemIcon] keeps the
/// icon.
///
/// Key prefixes: `album_tile_<id>` on the row, `album_expand_<id>` on the
/// disclosure chevron, which is only rendered when the album has children,
/// `album_menu_<id>` on the menu button, which is only rendered with
/// [onMenu], and `album_cover_<id>` on a cover from [AlbumCover].
///
/// ```dart
/// AlbumTreeTile(
///   album: album,
///   selectedAlbumId: controller.selectedAlbumId,
///   expandedIds: controller.expandedAlbumIds,
///   onSelected: controller.selectAlbum,
///   onToggleExpanded: controller.toggleAlbumExpanded,
///   onMenu: showAlbumMenu,
/// );
/// ```
class AlbumTreeTile extends StatelessWidget {
  /// Creates a row for [album] and its expanded descendants.
  const AlbumTreeTile({
    required this.album,
    required this.selectedAlbumId,
    required this.expandedIds,
    required this.onSelected,
    required this.onToggleExpanded,
    this.onMenu,
    this.depth = 0,
    this.systemIcon,
    this.coverBuilder,
    this.isCarrying = false,
    this.onPhotosDropped,
    super.key,
  });

  /// The album this row is for, with its sub-albums in
  /// [AlbumItem.children].
  final AlbumItem album;

  /// The [AlbumItem.id] currently selected anywhere in the tree, or null when
  /// nothing is.
  final int? selectedAlbumId;

  /// The ids of every expanded album. Membership decides both the chevron
  /// direction and whether children are rendered.
  final Set<int> expandedIds;

  /// Called with the album whose row was tapped.
  final ValueChanged<AlbumItem> onSelected;

  /// Called with the [AlbumItem.id] whose chevron was tapped. The caller adds
  /// or removes it from [expandedIds].
  final ValueChanged<int> onToggleExpanded;

  /// Called with the album whose menu button (`album_menu_<id>`) was tapped,
  /// or whose row was long-pressed or right-clicked, and the global position
  /// to open its menu at: the press, or under the button. Null renders no
  /// button and leaves both gestures unhandled, which is what system albums
  /// want.
  final void Function(AlbumItem album, Offset globalPosition)? onMenu;

  /// How deep this row sits in the tree, which sets its indent. Callers pass
  /// zero for a root; the tile increments it for its own children.
  final int depth;

  /// Replaces the album glyph, for a system album with its own icon.
  /// Descendants are not given it.
  final IconData? systemIcon;

  /// Builds the cover photo of an album with an [AlbumItem.coverId]. Null
  /// shows the glyph on every row. Passed down to the children.
  final Widget Function(BuildContext context, AlbumItem album)? coverBuilder;

  /// Whether photos are being carried out of the grid, which tints the albums
  /// that can take them and fades the rest (#5876).
  final bool isCarrying;

  /// Called with an album and the photos dropped on it. Null takes none.
  final void Function(AlbumItem album, PhotoCarry photos)? onPhotosDropped;

  /// Whether photos can be dropped on the row: into an album the caller fills
  /// by hand, other than the one showing, which they come from.
  bool get _takesPhotos =>
      onPhotosDropped != null &&
      album.canAddPhotos &&
      !album.isSystem &&
      !album.isCollection &&
      !album.isInbox &&
      album.id != selectedAlbumId;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final tokens = QuarkTokens.of(context);
    final isSelected = selectedAlbumId == album.id;
    final hasChildren = album.children.isNotEmpty;
    final isExpanded = expandedIds.contains(album.id);
    final indent = depth * tokens.spacingMd;
    final radius = BorderRadius.circular(tokens.radiusMd);
    final onMenu = this.onMenu;
    final openMenu = onMenu == null
        ? null
        : (Offset position) => onMenu(album, position);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        AlbumDropTarget(
          isCarrying: isCarrying,
          canTake: _takesPhotos,
          onDropped: (photos) => onPhotosDropped?.call(album, photos),
          onOpen: hasChildren && !isExpanded
              ? () => onToggleExpanded(album.id)
              : null,
          child: GestureDetector(
            onLongPressStart: openMenu == null
                ? null
                : (details) => openMenu(details.globalPosition),
            child: InkWell(
              mouseCursor: WidgetStateMouseCursor.clickable,
              key: ValueKey('album_tile_${album.id}'),
              onTap: () => onSelected(album),
              onSecondaryTapUp: openMenu == null
                  ? null
                  : (details) => openMenu(details.globalPosition),
              borderRadius: radius,
              child: Container(
                decoration: BoxDecoration(
                  color: isSelected
                      ? colorScheme.primary.withValues(alpha: 0.12)
                      : Colors.transparent,
                  borderRadius: radius,
                ),
                // A 48dp row, the minimum touch target (#2605). The chevron's
                // 48dp button is the row's leading gutter.
                constraints: const BoxConstraints(
                  minHeight: kMinInteractiveDimension,
                ),
                padding: EdgeInsets.only(left: indent, right: tokens.spacingSm),
                child: Row(
                  children: [
                    if (hasChildren)
                      IconButton(
                        key: ValueKey('album_expand_${album.id}'),
                        tooltip: isExpanded
                            ? 'Collapse ${album.name}'
                            : 'Expand ${album.name}',
                        icon: Icon(
                          isExpanded
                              ? QuarkIcons.expand_more
                              : QuarkIcons.chevron_right,
                        ),
                        iconSize: 16,
                        padding: EdgeInsets.zero,
                        color: colorScheme.onSurfaceVariant,
                        onPressed: () => onToggleExpanded(album.id),
                      )
                    else
                      const SizedBox(width: kMinInteractiveDimension),
                    AlbumCover(
                      album: album,
                      size: 24,
                      coverBuilder: systemIcon == null ? coverBuilder : null,
                      fallback: Icon(
                        systemIcon ?? QuarkIcons.photo_album_outlined,
                        size: 16,
                        color: isSelected
                            ? colorScheme.primary
                            : colorScheme.onSurfaceVariant,
                      ),
                    ),
                    SizedBox(width: tokens.spacingSm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            album.name,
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
                          if (album.sharedBy case final sharedBy?)
                            Text(
                              'Shared by $sharedBy',
                              style: TextStyle(
                                fontSize: 11,
                                color: tokens.mutedForeground,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                    if (album.isSharedByMe) ...[
                      Icon(
                        QuarkIcons.group_outlined,
                        key: ValueKey('album_shared_badge_${album.id}'),
                        size: 14,
                        color: tokens.mutedForeground,
                      ),
                      SizedBox(width: tokens.spacingXs),
                    ],
                    if (album.itemCount > 0)
                      // Ticks over when photos land in the album.
                      AnimatedSwitcher(
                        duration: reduceMotionOf(context)
                            ? Duration.zero
                            : const Duration(milliseconds: 250),
                        transitionBuilder: (child, animation) => FadeTransition(
                          opacity: animation,
                          child: ScaleTransition(
                            scale: animation,
                            child: child,
                          ),
                        ),
                        child: Text(
                          '${album.itemCount}',
                          key: ValueKey(album.itemCount),
                          style: TextStyle(
                            fontSize: 11,
                            color: tokens.mutedForeground,
                          ),
                        ),
                      ),
                    if (openMenu != null)
                      // A Builder for the button's own box, which the menu opens
                      // under.
                      Builder(
                        builder: (context) => IconButton(
                          key: ValueKey('album_menu_${album.id}'),
                          tooltip: 'Actions for ${album.name}',
                          icon: const Icon(QuarkIcons.more_vert),
                          iconSize: 16,
                          // The row is 13px text; a default 48px button would
                          // double its height.
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: 24,
                            height: 24,
                          ),
                          color: colorScheme.onSurfaceVariant,
                          onPressed: () => openMenu(quarkMenuAnchor(context)),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (isExpanded && hasChildren)
          for (final child in album.children)
            AlbumTreeTile(
              album: child,
              selectedAlbumId: selectedAlbumId,
              expandedIds: expandedIds,
              onSelected: onSelected,
              onToggleExpanded: onToggleExpanded,
              onMenu: onMenu,
              depth: depth + 1,
              coverBuilder: coverBuilder,
              isCarrying: isCarrying,
              onPhotosDropped: onPhotosDropped,
            ),
      ],
    );
  }
}
