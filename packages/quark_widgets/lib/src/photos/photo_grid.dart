import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/photo_grid_section.dart';
import '../models/photo_item.dart';
import '../theme/quark_tokens.dart';
import 'photo_grid/lazy_sectioned_photo_grid.dart';
import 'photo_grid/photo_carry_source.dart';
import 'photo_grid/photo_grid_drag_selection.dart';
import 'photo_grid/photo_grid_drag_target.dart';
import 'photo_grid/photo_grid_empty_space.dart';
import 'photo_grid/photo_grid_geometry.dart';
import 'photo_grid/photo_grid_placeholder.dart';
import 'photo_grid/photo_grid_reorder_tile.dart';
import 'photo_grid/photo_grid_section_header.dart';
import 'photo_grid_tile.dart';

/// A grid of [PhotoGridTile]s, as a sliver, with its loading, error, empty
/// and loading-more states.
///
/// A sliver rather than a box so it can share one scroll view with a
/// collapsed sidebar above it, which is how `QuarkSplitView` lays out a narrow
/// window. Put it in that widget's `slivers`, or in any `CustomScrollView`.
///
/// It never decides when to load. [isLoading], [error], [hasMore] and
/// [isLoadingMore] come in, and the caller fetches the next page when its
/// scroll view nears the end. The states, in order of precedence:
///
/// - [isLoading] with no photos yet: a centered spinner
/// - [error]: the message, centered
/// - no photos and nothing loading: [emptyState], which the caller words
/// - otherwise the grid, with one more cell holding a small spinner while
///   [hasMore] says there is another page
///
/// Gestures are reported by index into [photos]. [onDoubleTap] is offered on
/// remote photos outside selection mode only, since those are the only ones
/// that can be favorited; everywhere else a single tap fires immediately.
///
/// [onMenu] gives every remote photo a menu outside selection mode — a
/// button, a right-click and, unless [longPressOpensMenu] is off, a long
/// press, which then no longer calls [onLongPress]. A device photo has
/// nothing on the server to act on, so it gets none. See
/// [PhotoGridTile.onMenu].
///
/// [sections] splits [photos] into consecutive runs, each under a
/// [PhotoGridSectionHeader] that pins to the top of the viewport while its
/// run scrolls past. Every run is its own lazy grid, so only the visible
/// tiles are built however many sections there are. Indices in callbacks
/// still count across the whole of [photos].
///
/// Many photos take one gesture (#4171), and the grid only reports it; the
/// caller decides what ends up selected:
///
/// - A shift-click calls [onRangeSelect] instead of [onTap], for the caller
///   to select from the photo picked last to this one.
/// - A mouse drag is a rubber band: the tiles in the rows and columns
///   between where it started and the pointer. It starts on a tile, or with
///   [onCarryStart] on a tile's selection circle, since the tile itself is
///   then carried; and always beside the tiles.
/// - A long press that keeps going, on a phone, covers every tile between
///   the pressed one and the finger, in grid order. A swipe that does not
///   follow a long press still scrolls.
///
/// A drag calls [onDragSelectStart], then [onDragSelectUpdate] with every
/// index it covers each time that changes, then [onDragSelectEnd]. Held near
/// the top or bottom of the scroll view, it scrolls. It only covers loaded
/// tiles. Without [onDragSelectUpdate] a drag selects nothing.
///
/// [onCarryStart] lets a mouse pick a remote photo up and carry it out of the
/// grid, to an album (#5876). One of the [selectedIds] brings the whole
/// selection. A `DragTarget<PhotoCarry>` takes them, as `AlbumSidebar` has;
/// let go anywhere else, or with Escape, they float back. [onCarryEnd] says
/// it is over either way.
///
/// [onSelect] gives every tile under the mouse a selection circle before
/// anything is selected, to click, or to drag from.
///
/// [onReorder] lets photos be dragged onto one another, for an album's own
/// order (#4194): a mouse drags a tile at once, a finger holds it a moment
/// first, a shorter hold than a long press, so the hold picks the photo up
/// and no longer opens its menu or selects. Dropping it on another tile
/// calls [onReorder] with both indices. Outside [selectionMode] only.
/// Without [onCarryStart] a caller passes no [onDragSelectUpdate] beside it,
/// or a mouse drag would both select and move.
///
/// A library too big to load at once can be laid out whole (#4494): an item
/// made by [PhotoItem.placeholder] is drawn as a plain card, with nothing to
/// tap, select or drag over, and once a frame has built it the grid calls
/// [onPlaceholderShown] with its index, for the caller to fetch the page
/// holding it. The grid's [PhotoGridState] can then [PhotoGridState.jumpToIndex]
/// anywhere in it and report [PhotoGridState.indexAtTop], working out where
/// every tile sits from the counts alone, so a timeline scrubber can follow
/// and steer it.
///
/// Key prefixes: `photo_grid` on the grid, `photo_grid_section_<id>` on each
/// section header, `photo_grid_loading_more` on the trailing spinner cell,
/// `photo_grid_placeholder_<id>` on a placeholder, and every tile's own
/// `photo_tile_<id>`,
/// `photo_tile_check_<id>` and `photo_tile_menu_<id>`; `photo_carry_count` on
/// how many photos are carried.
///
/// ```dart
/// CustomScrollView(
///   slivers: [
///     PhotoGrid(
///       photos: controller.photos,
///       crossAxisCount: 4,
///       selectedIds: controller.selectedIds,
///       hasMore: controller.hasMore,
///       emptyState: const Text('No photos yet'),
///       thumbnailBuilder: (context, photo) => Image.network(urlFor(photo)),
///       onTap: open,
///       onLongPress: (index) => controller.select(index),
///       onRangeSelect: (index) => controller.selectRangeTo(index),
///       onDragSelectStart: controller.beginDragSelection,
///       onDragSelectUpdate: controller.updateDragSelection,
///       onDragSelectEnd: controller.endDragSelection,
///     ),
///   ],
/// );
/// ```
class PhotoGrid extends StatefulWidget {
  /// Creates a grid of [photos].
  const PhotoGrid({
    required this.photos,
    required this.crossAxisCount,
    required this.emptyState,
    required this.thumbnailBuilder,
    required this.onTap,
    required this.onLongPress,
    this.onDoubleTap,
    this.onMenu,
    this.onStackTap,
    this.onRangeSelect,
    this.onDragSelectStart,
    this.onDragSelectUpdate,
    this.onDragSelectEnd,
    this.onSelect,
    this.onCarryStart,
    this.onCarryEnd,
    this.onPlaceholderShown,
    this.onReorder,
    this.sections,
    this.longPressOpensMenu = true,
    this.selectedIds = const {},
    this.selectionMode = false,
    this.isLoading = false,
    this.error,
    this.hasMore = false,
    this.isLoadingMore = false,
    super.key,
  });

  /// The photos to show, in order.
  final List<PhotoItem> photos;

  /// How many tiles fit across a row. The caller decides from the width it
  /// has and the density the user chose.
  final int crossAxisCount;

  /// What fills the space when there are no photos and nothing is loading.
  final Widget emptyState;

  /// Builds the thumbnail inside each tile.
  final Widget Function(BuildContext context, PhotoItem item) thumbnailBuilder;

  /// Called with the index of the tile that was tapped.
  final ValueChanged<int> onTap;

  /// Called with the index of the tile that was long-pressed.
  final ValueChanged<int> onLongPress;

  /// Called with the index of the tile that was double-tapped. Only remote
  /// photos outside [selectionMode] offer it. Null offers it nowhere.
  final ValueChanged<int>? onDoubleTap;

  /// Called with a tile's index and the global position to open its menu at.
  /// Offered on remote photos outside [selectionMode] only. Null gives the
  /// tiles no menu.
  final void Function(int index, Offset globalPosition)? onMenu;

  /// Called with the index of a stack whose badge was tapped, to open or fold
  /// it (#4184). Null leaves the badges drawn but not tappable.
  final ValueChanged<int>? onStackTap;

  /// Called with the index of a tile clicked or tapped with Shift held,
  /// instead of [onTap]. Null leaves a shift-click a plain [onTap].
  final ValueChanged<int>? onRangeSelect;

  /// Called when a drag starts selecting, before its first
  /// [onDragSelectUpdate].
  final VoidCallback? onDragSelectStart;

  /// Called with every index the running drag covers, in order, whenever
  /// that changes. It holds the whole of what the drag covers, so a drag
  /// that turns back leaves tiles out it reported before. Null turns drag
  /// selection off.
  final ValueChanged<List<int>>? onDragSelectUpdate;

  /// Called when the pointer of a selecting drag lifts.
  final VoidCallback? onDragSelectEnd;

  /// Called with the index of a tile whose selection circle was clicked
  /// outside [selectionMode]. Null shows no circle there.
  final ValueChanged<int>? onSelect;

  /// Called with the [PhotoItem.id]s a mouse just picked up. Null leaves the
  /// photos where they are.
  final ValueChanged<List<String>>? onCarryStart;

  /// Called when the photos picked up were dropped or given up on.
  final VoidCallback? onCarryEnd;

  /// Called after a frame with the index of each [PhotoItem.placeholder] it
  /// built: the slots scrolled into view, or near it. Called again each time
  /// one is built anew, so the caller keeps track of what it has asked for.
  final ValueChanged<int>? onPlaceholderShown;

  /// Called with the index of a photo dragged onto another and that photo's
  /// index, for the caller to move the first to where the second is. Null
  /// leaves the photos where they are.
  final void Function(int from, int to)? onReorder;

  /// Whether a long press opens a tile's menu rather than calling
  /// [onLongPress]. See [PhotoGridTile.longPressOpensMenu].
  final bool longPressOpensMenu;

  /// Splits [photos], in order, into runs with a pinned header each. Their
  /// counts must add up to the length of [photos]. Null or empty draws one
  /// grid with no headers.
  final List<PhotoGridSection>? sections;

  /// The [PhotoItem.id]s in the selection.
  final Set<String> selectedIds;

  /// Whether photos are being selected, which every tile draws.
  final bool selectionMode;

  /// Whether the first load is in flight. Shows a spinner only while there
  /// are no photos, so a refresh keeps the current grid on screen.
  final bool isLoading;

  /// A user-facing message for a load that failed, or null.
  final String? error;

  /// Whether another page exists, which appends a spinner cell.
  final bool hasMore;

  /// Whether the next page is in flight. Holds back [emptyState] while it is,
  /// so an empty first page does not flash "nothing here".
  final bool isLoadingMore;

  @override
  State<PhotoGrid> createState() => PhotoGridState();
}

/// The state of a [PhotoGrid]: the drag selection that follows a pointer
/// across its tiles, which outlives a rebuild mid-drag, and where its tiles
/// sit, for [jumpToIndex] and [indexAtTop].
class PhotoGridState extends State<PhotoGrid> {
  final PhotoGridDragSelection _drag = PhotoGridDragSelection();

  /// The placeholders built since the last frame, reported after it.
  final Set<int> _shown = {};

  /// The grid as last laid out, or null before its first layout and while
  /// it shows a state rather than photos.
  ({double top, PhotoGridGeometry geometry})? get _layout {
    final sliver = context.findRenderObject();
    if (sliver is! RenderSliver || sliver.geometry == null) return null;
    final viewport = RenderAbstractViewport.maybeOf(sliver);
    final PhotoGrid(:photos, :crossAxisCount, :sections) = widget;
    final RenderObject? box = viewport;
    if (viewport == null || box is! RenderBox || photos.isEmpty) return null;
    return (
      // The scroll offset that brings the grid's top to the viewport's.
      top: viewport.getOffsetToReveal(sliver, 0).offset,
      geometry: PhotoGridGeometry(
        crossAxisExtent: box.size.width,
        crossAxisCount: crossAxisCount,
        gap: QuarkTokens.of(context).spacingXs / 2,
        headerExtent: PhotoGridSectionHeader.extentOf(context),
        photoCount: photos.length,
        sectionCounts: [...?sections?.map((section) => section.count)],
      ),
    );
  }

  /// Scrolls the scroll view holding the grid so the row of the photo at
  /// [index] is the first in view, under its section's header. Does nothing
  /// before the grid has been laid out with photos.
  void jumpToIndex(int index) {
    final layout = _layout;
    final position = Scrollable.maybeOf(context)?.position;
    if (layout == null || position == null) return;
    final offset = layout.top + layout.geometry.scrollOffsetOf(index);
    position.jumpTo(
      offset.clamp(position.minScrollExtent, position.maxScrollExtent),
    );
  }

  /// The index of the first photo in the row at the top of the view, or
  /// null before the grid has been laid out with photos. Above the grid it
  /// is the first photo.
  int? get indexAtTop {
    final layout = _layout;
    final position = Scrollable.maybeOf(context)?.position;
    if (layout == null || position == null) return null;
    return layout.geometry.indexAtScrollOffset(position.pixels - layout.top);
  }

  void _placeholderBuilt(int index) {
    if (widget.onPlaceholderShown == null) return;
    if (_shown.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final shown = [..._shown];
        _shown.clear();
        if (!mounted) return;
        shown.forEach(widget.onPlaceholderShown!);
      });
    }
    _shown.add(index);
  }

  @override
  void dispose() {
    _drag.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final PhotoGrid(
      :photos,
      :crossAxisCount,
      :emptyState,
      :thumbnailBuilder,
      :onTap,
      :onLongPress,
      :longPressOpensMenu,
      :selectedIds,
      :selectionMode,
      :isLoading,
      :error,
      :hasMore,
      :isLoadingMore,
      :onDoubleTap,
      :onMenu,
      :onStackTap,
      :onRangeSelect,
      :onReorder,
      :onSelect,
      :onCarryStart,
      :sections,
    ) = widget;
    final gap = QuarkTokens.of(context).spacingXs / 2;

    if (isLoading && photos.isEmpty) {
      return const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: QuarkLoader()),
      );
    }
    if (error != null) {
      return SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: Text(error, textAlign: TextAlign.center)),
      );
    }
    if (photos.isEmpty && !isLoadingMore) {
      return SliverFillRemaining(hasScrollBody: false, child: emptyState);
    }

    final sectionStarts = <int>[];
    var counted = 0;
    for (final section in sections ?? const <PhotoGridSection>[]) {
      sectionStarts.add(counted);
      counted += section.count;
    }
    _drag.configure(
      crossAxisCount: crossAxisCount,
      photoCount: photos.length,
      sectionStarts: sectionStarts,
      scrollable: Scrollable.maybeOf(context),
      viewId: View.of(context).viewId,
      onStart: widget.onDragSelectStart,
      onUpdate: widget.onDragSelectUpdate,
      onEnd: widget.onDragSelectEnd,
    );
    final gridDelegate = SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: crossAxisCount,
      crossAxisSpacing: gap,
      mainAxisSpacing: gap,
    );
    const loadingMore = Center(
      key: ValueKey('photo_grid_loading_more'),
      child: Padding(padding: EdgeInsets.all(16), child: QuarkLoader()),
    );

    Widget tile(int index) {
      final photo = photos[index];
      if (photo.isPlaceholder) {
        _placeholderBuilt(index);
        return PhotoGridPlaceholder(
          key: ValueKey('photo_grid_placeholder_${photo.id}'),
        );
      }
      final tile = PhotoGridTile(
        item: photo,
        isSelected: selectedIds.contains(photo.id),
        selectionMode: selectionMode,
        thumbnailBuilder: thumbnailBuilder,
        onTap: () =>
            onRangeSelect != null && HardwareKeyboard.instance.isShiftPressed
            ? onRangeSelect(index)
            : onTap(index),
        onLongPress: () {
          onLongPress(index);
          _drag.longPressed(index);
        },
        onDoubleTap: onDoubleTap != null && photo.isRemote && !selectionMode
            ? () => onDoubleTap(index)
            : null,
        onMenu: onMenu != null && photo.isRemote && !selectionMode
            ? (position) => onMenu(index, position)
            : null,
        longPressOpensMenu: longPressOpensMenu,
        onStackTap: onStackTap != null && photo.isStack
            ? () => onStackTap(index)
            : null,
        onSelect: onSelect == null ? null : () => onSelect(index),
        onSelectPointerDown: (event) => _drag.pointerDown(index, event),
      );
      final carries = onCarryStart != null && photo.isRemote;
      final reorders = onReorder != null && !selectionMode;
      final source = !carries && !reorders
          ? tile
          : PhotoCarrySource(
              index: index,
              ids: selectionMode && selectedIds.contains(photo.id)
                  ? [...selectedIds]
                  : [photo.id],
              feedback: thumbnailBuilder(context, photo),
              canLift: (event) => !_drag.follows(event.pointer),
              touch: reorders,
              onStart: carries ? onCarryStart : null,
              onEnd: carries ? widget.onCarryEnd : null,
              child: tile,
            );
      return PhotoGridDragTarget(
        key: ValueKey(photo.id),
        selection: _drag,
        index: index,
        mouseCarries: carries,
        child: reorders
            ? PhotoGridReorderTile(
                index: index,
                onReorder: onReorder,
                child: source,
              )
            : source,
      );
    }

    if (sections == null || sections.isEmpty) {
      return _selectable(
        SliverPadding(
          padding: EdgeInsets.all(gap),
          sliver: SliverGrid(
            key: const ValueKey('photo_grid'),
            gridDelegate: gridDelegate,
            delegate: SliverChildBuilderDelegate(
              (context, index) =>
                  index >= photos.length ? loadingMore : tile(index),
              childCount: photos.length + (hasMore ? 1 : 0),
            ),
          ),
        ),
      );
    }

    assert(
      sections.fold<int>(0, (sum, s) => sum + s.count) == photos.length,
      'The section counts must add up to the number of photos.',
    );
    final slices = <PhotoGridSectionSlice>[];
    var start = 0;
    for (final section in sections) {
      final first = start;
      start += section.count;
      if (section.count == 0) continue;
      slices.add((section: section, first: first));
    }
    return _selectable(
      LazySectionedPhotoGrid(
        key: const ValueKey('photo_grid'),
        sections: slices,
        crossAxisCount: crossAxisCount,
        gap: gap,
        headerExtent: PhotoGridSectionHeader.extentOf(context),
        photoCount: photos.length,
        hasMore: hasMore,
        loadingMore: loadingMore,
        gridDelegate: gridDelegate,
        tileBuilder: tile,
      ),
    );
  }

  /// Lets a mouse drag that starts beside the photos of [grid] select them.
  Widget _selectable(Widget grid) =>
      PhotoGridEmptySpace(onPointerDown: _drag.pointerDownBeside, sliver: grid);
}
