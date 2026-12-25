import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_tappable.dart';
import '../models/panorama_kind.dart';
import '../models/photo_item.dart';
import 'guest_upload_badge.dart';
import 'photo_comment_badge.dart';
import 'live_badge.dart';
import 'panorama_badge.dart';
import 'shared_library_badge.dart';
import 'stack_badge.dart';
import 'video_badge.dart';

/// One square of a photo grid: the thumbnail, a live badge, a video's
/// [VideoBadge], a stack's [StackBadge], a panorama's or a 360 photo's compact
/// [PanoramaBadge], a [SharedLibraryBadge], a favorite star, and the selection chrome while photos are
/// being selected.
///
/// The live badge and the selection checkbox share the top left corner and
/// the menu button takes the top right, so the panorama chip sits bottom
/// right, above the shared library mark (#4181) and the favorite star
/// (#4505).
///
/// An item that stands for a stack ([PhotoItem.isStack], #4184) shows its
/// badge in the bottom left corner; [onStackTap] makes the badge a button
/// that opens or folds the stack, and a screen reader hears the tile as
/// "Stack of 15 photos" before the photo's name.
///
/// The tile only reports gestures. What a tap means — opening the photo or
/// toggling it in the selection — is the caller's decision, so [onTap],
/// [onLongPress] and [onDoubleTap] fire the same way in and out of
/// [selectionMode]. [selectionMode] and [isSelected] only change what is drawn:
/// a dim over every unselected photo, a primary border around every selected
/// one, and a checkbox in the corner.
///
/// The thumbnail comes from [thumbnailBuilder], because drawing one needs the
/// network or a device API the package does not depend on.
///
/// The overlay colors are fixed rather than themed on purpose: like
/// [LiveBadge], they are drawn on top of a photograph, not on a surface.
///
/// Give it [onMenu] and the tile has a menu: a `more_vert` button in the top
/// right corner, and a right-click or a long press that open the same menu
/// where the pointer is. A long press then calls [onMenu] instead of
/// [onLongPress], unless [longPressOpensMenu] is off, which keeps the long
/// press for [onLongPress] (selection, say) while the button and the
/// right-click still open the menu. On the web the browser shows its own menu on a right-click
/// too, unless the caller has turned it off with `BrowserContextMenu`.
///
/// A screen reader hears the tile as a button named for [PhotoItem.name],
/// prefixed "Video" for a video (#3428), "Panorama" or "360 photo" for a
/// projected photo (#4505), and while selecting, whether it is
/// selected (#2603). A keyboard reaches it with
/// Tab and opens it with Enter or Space, as a [QuarkTappable] (#2604).
///
/// Key prefixes: `photo_tile_<id>` on the tile, `photo_tile_check_<id>` on
/// the selection checkbox, which is only rendered in [selectionMode],
/// `photo_tile_menu_<id>` on the menu button, which is only rendered with
/// [onMenu], and `photo_tile_stack_<id>` on a stack's badge.
///
/// ```dart
/// PhotoGridTile(
///   item: photo,
///   isSelected: controller.selectedIds.contains(photo.id),
///   selectionMode: controller.selectionMode,
///   thumbnailBuilder: (context, photo) => Image.network(urlFor(photo)),
///   onTap: () => open(photo),
///   onLongPress: () => controller.toggleSelection(photo.id),
/// );
/// ```
class PhotoGridTile extends StatelessWidget {
  /// Creates the tile for [item].
  const PhotoGridTile({
    required this.item,
    required this.thumbnailBuilder,
    required this.onTap,
    required this.onLongPress,
    this.isSelected = false,
    this.selectionMode = false,
    this.onDoubleTap,
    this.onMenu,
    this.longPressOpensMenu = true,
    this.onStackTap,
    super.key,
  });

  /// The photo this tile shows.
  final PhotoItem item;

  /// Builds the thumbnail that fills the tile.
  final Widget Function(BuildContext context, PhotoItem item) thumbnailBuilder;

  /// Whether [item] is in the selection. Draws the border and fills the
  /// checkbox, in [selectionMode] only.
  final bool isSelected;

  /// Whether photos are being selected. Draws the dim and the checkbox, and
  /// hides the favorite star so the two do not compete.
  final bool selectionMode;

  /// Called when the tile is tapped.
  final VoidCallback onTap;

  /// Called when the tile is long-pressed.
  final VoidCallback onLongPress;

  /// Called when the tile is double-tapped. Null leaves double tap
  /// unrecognized, which keeps a single tap from waiting to see whether a
  /// second one follows.
  final VoidCallback? onDoubleTap;

  /// Called with the global position to open the tile's menu at: below the
  /// menu button when it is tapped, or where the tile was right-clicked or
  /// long-pressed. Null leaves the tile without a menu.
  final ValueChanged<Offset>? onMenu;

  /// Whether a long press opens the menu rather than calling [onLongPress].
  /// Ignored without [onMenu].
  final bool longPressOpensMenu;

  /// Called when a stack's badge is tapped, to open or fold the stack. Null
  /// draws the badge without making it a button.
  final VoidCallback? onStackTap;

  /// Width of the dark disc behind the menu glyph.
  static const double menuDiscSize = 20;

  /// Size of the menu glyph inside its disc.
  static const double menuIconSize = 14;

  /// Gap between the menu disc and the tile's top and right edges, the same
  /// as the badges in the other corners.
  static const double menuDiscInset = 4;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final onMenu = this.onMenu;
    final projection = item.projection;
    final star = item.isFavorite && !selectionMode;
    final longPressMenu = onMenu != null && longPressOpensMenu;
    // Pure black or white at low alpha, never a themed neutral: a tinted
    // hairline picks up the page behind it and reads as dirt on the photo.
    final outline = theme.brightness == Brightness.dark
        ? Colors.white.withValues(alpha: 0.1)
        : Colors.black.withValues(alpha: 0.1);

    // A button named for the photo, so a screen reader has something to say
    // about a thumbnail (#2603), and selected or not while selecting.
    return Semantics(
      container: true,
      button: true,
      label: [
        if (item.isStack)
          item.stackKind == PhotoStackKind.raw
              ? 'RAW and JPEG pair'
              : 'Stack of ${item.stackCount} photos',
        if (item.isVideo) 'Video',
        if (projection != null)
          projection == PanoramaKind.sphere ? '360 photo' : 'Panorama',
        item.name,
        if (item.inSharedLibrary) SharedLibraryBadge.label,
        if (item.addedByGuest) GuestUploadBadge.label(item.guestName),
        if (item.commentCount > 0)
          PhotoCommentBadge.label(
            item.commentCount,
            hasNew: item.hasNewComments,
          ),
      ].join(', '),
      selected: selectionMode ? isSelected : null,
      // The pointer gestures below stay out of the semantics tree: their
      // secondary tap reads as a second tap action, which split the tile into
      // a labeled node and an unlabeled one. The long press they offered a
      // screen reader is offered here instead.
      onLongPress: longPressMenu ? () => onMenu(Offset.zero) : onLongPress,
      // A Tab stop that opens with Enter or Space and shows a ring while it
      // has focus (#2604). The menu stays reachable through its button.
      child: QuarkTappable(
        key: ValueKey('photo_tile_${item.id}'),
        onTap: onTap,
        mouseCursor: selectionMode ? MouseCursor.defer : null,
        child: GestureDetector(
          excludeFromSemantics: true,
          onLongPress: longPressMenu ? null : onLongPress,
          onLongPressStart: longPressMenu
              ? (details) => onMenu(details.globalPosition)
              : null,
          onSecondaryTapUp: onMenu == null
              ? null
              : (details) => onMenu(details.globalPosition),
          onDoubleTap: onDoubleTap,
          child: Stack(
            fit: StackFit.expand,
            children: [
              thumbnailBuilder(context, item),
              // An inset hairline, so a white photo on a light page, or a dark
              // one on a dark page, still has an edge.
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(border: Border.all(color: outline)),
                ),
              ),
              if (item.hasLiveVideo)
                const Positioned(top: 4, left: 4, child: LiveBadge()),
              if (item.isVideo)
                Positioned(
                  bottom: 4,
                  left: 4,
                  child: VideoBadge(duration: item.duration),
                ),
              if (item.isStack)
                Positioned(
                  // A tappable badge brings its own inset around its 48dp
                  // target.
                  bottom: onStackTap == null ? StackBadge.inset : 0,
                  left: onStackTap == null ? StackBadge.inset : 0,
                  child: StackBadge(
                    key: ValueKey('photo_tile_stack_${item.id}'),
                    kind: item.stackKind!,
                    count: item.stackCount,
                    expanded: item.stackExpanded,
                    onTap: onStackTap,
                  ),
                ),
              if (projection != null ||
                  item.inSharedLibrary ||
                  item.addedByGuest ||
                  item.commentCount > 0 ||
                  star)
                Positioned(
                  bottom: 4,
                  right: 4,
                  // A column, not a row: the corner stays narrow enough to
                  // leave a stack's badge room on a small tile.
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    spacing: 4,
                    children: [
                      // The tile's label already says what it is.
                      if (projection != null)
                        ExcludeSemantics(
                          child: PanoramaBadge(kind: projection),
                        ),
                      if (item.commentCount > 0)
                        ExcludeSemantics(
                          child: PhotoCommentBadge(
                            count: item.commentCount,
                            hasNew: item.hasNewComments,
                          ),
                        ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 4,
                        children: [
                          if (item.addedByGuest)
                            ExcludeSemantics(
                              child: GuestUploadBadge(
                                guestName: item.guestName,
                              ),
                            ),
                          if (item.inSharedLibrary)
                            const ExcludeSemantics(child: SharedLibraryBadge()),
                          if (star)
                            const Icon(
                              QuarkIcons.star,
                              size: 16,
                              color: Colors.white,
                              shadows: [
                                Shadow(blurRadius: 4, color: Colors.black54),
                              ],
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              if (onMenu != null)
                Positioned(
                  top: 0,
                  right: 0,
                  // A Builder for the button's own box, which the menu opens
                  // under.
                  child: Builder(
                    builder: (context) => IconButton(
                      key: ValueKey('photo_tile_menu_${item.id}'),
                      tooltip: 'More',
                      iconSize: menuIconSize,
                      padding: EdgeInsets.zero,
                      // A 48dp target around a 20-pixel disc tucked into the
                      // corner: the disc leaves the photo the tile, but a
                      // finger needs more than that to land on it (#2605).
                      constraints: const BoxConstraints.tightFor(
                        width: kMinInteractiveDimension,
                        height: kMinInteractiveDimension,
                      ),
                      style: IconButton.styleFrom(
                        foregroundColor: Colors.white,
                      ),
                      icon: const SizedBox.square(
                        dimension: kMinInteractiveDimension,
                        child: Align(
                          alignment: Alignment.topRight,
                          child: Padding(
                            padding: EdgeInsets.all(menuDiscInset),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.black38,
                                shape: BoxShape.circle,
                              ),
                              child: SizedBox.square(
                                dimension: menuDiscSize,
                                child: Icon(QuarkIcons.more_vert),
                              ),
                            ),
                          ),
                        ),
                      ),
                      onPressed: () {
                        final box = context.findRenderObject()! as RenderBox;
                        onMenu(
                          box.localToGlobal(box.size.bottomLeft(Offset.zero)),
                        );
                      },
                    ),
                  ),
                ),
              if (selectionMode && !isSelected)
                ColoredBox(color: Colors.black.withValues(alpha: 0.3)),
              if (selectionMode && isSelected)
                DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(color: colorScheme.primary, width: 3),
                  ),
                ),
              if (selectionMode)
                Positioned(
                  top: 6,
                  left: 6,
                  child: AnimatedContainer(
                    key: ValueKey('photo_tile_check_${item.id}'),
                    duration: const Duration(milliseconds: 150),
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isSelected
                          ? colorScheme.primary
                          : Colors.transparent,
                      border: Border.all(
                        color: isSelected
                            ? colorScheme.primary
                            : Colors.white.withValues(alpha: 0.8),
                        width: 2,
                      ),
                    ),
                    child: isSelected
                        ? Icon(
                            QuarkIcons.check,
                            size: 14,
                            color: colorScheme.onPrimary,
                          )
                        : null,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
