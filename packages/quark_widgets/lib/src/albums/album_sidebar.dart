import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/drag_edge_scroll.dart';
import '../core/quark_loader.dart';
import '../models/album_item.dart';
import '../models/album_sort.dart';
import '../models/photo_carry.dart';
import '../models/smart_album.dart';
import '../theme/quark_tokens.dart';
import 'album_sidebar/album_sidebar_create_button.dart';
import 'album_sidebar/album_sidebar_new_album.dart';
import 'album_sidebar/album_sidebar_section_toggle.dart';
import 'album_sidebar/album_sidebar_sort_button.dart';
import 'album_sidebar/album_sidebar_view_tile.dart';
import 'album_tree_tile.dart';

/// The album section of a sidebar: an "Albums" header with a create button,
/// and the album tree underneath.
///
/// Holds nothing. The albums, the selection, and which branches are expanded
/// all come in, and every action goes out, so the caller can reload the list,
/// expand a branch, or open a context menu of its own. System albums get
/// their own glyph (a star for favorites) and no menu, since the server
/// maintains them rather than the user. A rule-based collection gets a
/// filter glyph and keeps its menu, since its rules are the user's. The To-Do
/// collection ([AlbumItem.isInbox]) gets an inbox glyph and its count, and
/// sits with the system albums at the top; it keeps its menu, which the
/// caller fills with what To-Do allows.
///
/// Give it [onCreateCollection] and the create button opens a menu choosing
/// an album or a collection.
///
/// By default the list fills its parent and scrolls on its own. Set
/// [shrinkWrap] wherever the parent hands it unbounded height, such as a
/// sliver, where filling is a hard layout error (#1599).
///
/// Give it [onAllPhotosSelected] and an "All photos" row leads the list, above
/// every album, highlighted whenever [selectedAlbumId] and
/// [selectedSmartAlbum] are both null. It stays visible while the albums
/// load, fail, or turn out to be empty, since the library is still there to
/// go back to.
///
/// Give it [smartAlbums] and [onSmartAlbumSelected] and a row for each sits
/// under the system albums (Favorites and To-Do), above the user's own:
/// "Recently added", "Recently deleted" (#4180). "Shared library" (#4181)
/// sits right under "All photos" instead. They are views, not albums,
/// so they have no menu, and they stay visible while the albums load, fail
/// or turn out to be empty, under "All photos". [smartAlbumCounts] puts a
/// count beside each.
///
/// Give it [onSortChanged] and a sort button sits beside the create button,
/// offering every [AlbumSort] with [sort] checked. The widget never reorders
/// [albums] itself: the caller applies the choice and passes the list back in.
///
/// Give it [coverBuilder] and each user album with a cover shows it in place
/// of its glyph (#4194); system albums and collections keep theirs.
///
/// Give it [onToggleSection] and the "Albums" label becomes a button with a
/// chevron that folds the whole section down to its header. Whether it is
/// folded is the caller's state, [isSectionExpanded] in and [onToggleSection]
/// out, apart from [expandedIds], which still says which branches are open
/// once the section is. The sort and create buttons stay in the header either
/// way.
///
/// Key prefixes: `album_section_toggle` on the "Albums" label when it is a
/// button, `album_create` on the create button and, with
/// [onCreateCollection], `album_create_album` and `album_create_collection`
/// on its menu's rows, `album_sort` and
/// `album_sort_option_<id>` on the sort button and its menu rows,
/// `album_sidebar_all_photos` on the "All photos" row,
/// `album_sidebar_<SmartAlbum.id>` on each smart album's row
/// (`album_sidebar_recently_added`), `album_sidebar_shared_heading` on the
/// "Shared with me" heading when [sharedAlbums] is non-empty, and every album
/// row's own `album_tile_<id>`, `album_expand_<id>`, `album_menu_<id>` and
/// `album_cover_<id>` from [AlbumTreeTile].
///
/// ```dart
/// AlbumSidebar(
///   albums: controller.albums,
///   isLoading: controller.albumsLoading,
///   expandedIds: controller.expandedAlbumIds,
///   selectedAlbumId: controller.selectedAlbumId,
///   onAllPhotosSelected: controller.showAllPhotos,
///   smartAlbums: SmartAlbum.values,
///   smartAlbumCounts: {SmartAlbum.recentlyAdded: controller.recentCount},
///   selectedSmartAlbum: controller.smartAlbum,
///   onSmartAlbumSelected: controller.showSmartAlbum,
///   onAlbumSelected: openAlbum,
///   onToggleExpanded: controller.toggleAlbumExpanded,
///   onCreateAlbum: promptForNewAlbum,
///   onAlbumMenu: showAlbumMenu,
///   sort: controller.albumSort,
///   onSortChanged: controller.setAlbumSort,
///   isSectionExpanded: controller.albumsSectionExpanded,
///   onToggleSection: controller.toggleAlbumsSectionExpanded,
/// );
/// ```
class AlbumSidebar extends StatelessWidget {
  /// Creates the album section over [albums].
  const AlbumSidebar({
    required this.albums,
    required this.expandedIds,
    required this.onAlbumSelected,
    required this.onToggleExpanded,
    required this.onCreateAlbum,
    this.sharedAlbums = const [],
    this.onCreateCollection,
    this.onAlbumMenu,
    this.onAllPhotosSelected,
    this.smartAlbums = const [],
    this.smartAlbumCounts = const {},
    this.selectedSmartAlbum,
    this.onSmartAlbumSelected,
    this.selectedAlbumId,
    this.showsOtherView = false,
    this.sort = AlbumSort.nameAsc,
    this.onSortChanged,
    this.isLoading = false,
    this.error,
    this.shrinkWrap = false,
    this.isSectionExpanded = true,
    this.onToggleSection,
    this.coverBuilder,
    this.isCarrying = false,
    this.onPhotosDropped,
    this.onPhotosDroppedOnNew,
    this.newAlbum,
    this.newAlbumNameProblem,
    this.onNewAlbumNamed,
    super.key,
  });

  /// The root albums, in display order, each with its sub-albums.
  final List<AlbumItem> albums;

  /// Albums other household members have shared with the caller, shown under a
  /// "Shared with me" heading below the caller's own albums (#1952).
  final List<AlbumItem> sharedAlbums;

  /// The ids of every expanded album.
  final Set<int> expandedIds;

  /// Called with the album whose row was tapped.
  final ValueChanged<AlbumItem> onAlbumSelected;

  /// Called with the id whose chevron was tapped.
  final ValueChanged<int> onToggleExpanded;

  /// Called when the create button is tapped.
  final VoidCallback onCreateAlbum;

  /// Called when the collection's create button is tapped. Null leaves the
  /// button out.
  final VoidCallback? onCreateCollection;

  /// Called with a user album whose menu button was tapped, or whose row was
  /// long-pressed or right-clicked, and the global position to open its menu
  /// at. Null renders no menu buttons. Never called for a system album.
  final void Function(AlbumItem album, Offset globalPosition)? onAlbumMenu;

  /// Called when the "All photos" row (key `album_sidebar_all_photos`) is
  /// tapped. Null leaves the row out entirely.
  final VoidCallback? onAllPhotosSelected;

  /// The smart albums to show a row for, in order. Empty, or a null
  /// [onSmartAlbumSelected], shows none.
  final List<SmartAlbum> smartAlbums;

  /// How many photos each smart album holds, shown beside its row. One
  /// missing shows no count.
  final Map<SmartAlbum, int> smartAlbumCounts;

  /// The smart album highlighted as selected, or null for none.
  final SmartAlbum? selectedSmartAlbum;

  /// Called with the smart album whose row (key
  /// `album_sidebar_<SmartAlbum.id>`) was tapped. Null leaves the rows out.
  final ValueChanged<SmartAlbum>? onSmartAlbumSelected;

  /// The id highlighted as selected, or null for none. With
  /// [onAllPhotosSelected] set, null highlights the "All photos" row unless
  /// [selectedSmartAlbum] is set or [showsOtherView] says another view is
  /// showing.
  final int? selectedAlbumId;

  /// Whether a view outside this list is showing, such as a media type view
  /// (#4178), so "All photos" is not highlighted while no album is.
  final bool showsOtherView;

  /// The order [albums] arrive in, checked in the sort menu.
  final AlbumSort sort;

  /// Called with the order the user picked from the sort menu. Null leaves
  /// the sort button out.
  final ValueChanged<AlbumSort>? onSortChanged;

  /// Whether the albums are loading. Shows a `QuarkLoader` in place of the
  /// list.
  final bool isLoading;

  /// A user-facing message for a load that failed, or null.
  final String? error;

  /// Size to the list's own height instead of filling the parent.
  final bool shrinkWrap;

  /// Whether the section's body is showing: the "All photos" row, the album
  /// tree, and the loading, error and empty states. False leaves only the
  /// header, so nothing under it is laid out, focusable, or read out.
  final bool isSectionExpanded;

  /// Called when the "Albums" label (key `album_section_toggle`) is tapped
  /// or activated from the keyboard. Null leaves the label a plain heading
  /// with no chevron.
  final VoidCallback? onToggleSection;

  /// Builds the cover photo of an album with an [AlbumItem.coverId]. Null
  /// shows every album's glyph.
  final Widget Function(BuildContext context, AlbumItem album)? coverBuilder;

  /// Whether photos are being carried out of the grid. Shows the albums even
  /// while the section is folded, tints the ones that can take the photos,
  /// fades the rest, and scrolls the list when they near its edge (#5876).
  final bool isCarrying;

  /// Called with an album and the photos dropped on it. Null takes none.
  final void Function(AlbumItem album, PhotoCarry photos)? onPhotosDropped;

  /// Called with the photos dropped on the "New album" row, which leads the
  /// section while photos are carried. Null leaves the row out.
  final ValueChanged<PhotoCarry>? onPhotosDroppedOnNew;

  /// The album a drop on that row just made. The row stays, holding its name
  /// to type over, until [onNewAlbumNamed]; it joins the others after.
  final AlbumItem? newAlbum;

  /// Why [newAlbum] cannot have a name, or null when it can.
  final String? Function(String name)? newAlbumNameProblem;

  /// Called with the name [newAlbum] keeps, the one it has when nothing else
  /// was typed.
  final ValueChanged<String>? onNewAlbumNamed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onPhotosDroppedOnNew = this.onPhotosDroppedOnNew;
    final albums = newAlbum == null || isCarrying
        ? this.albums
        : [
            for (final album in this.albums)
              if (album.id != newAlbum?.id) album,
          ];
    final onAllPhotosSelected = this.onAllPhotosSelected;
    final onSortChanged = this.onSortChanged;
    final onSmartAlbumSelected = this.onSmartAlbumSelected;
    List<Widget> rowsFor(bool Function(SmartAlbum smart) test) => [
      if (onSmartAlbumSelected != null)
        for (final smart in smartAlbums.where(test))
          AlbumSidebarViewTile(
            isFaded: isCarrying,
            rowKey: ValueKey('album_sidebar_${smart.id}'),
            icon: smart.icon,
            label: smart.label,
            count: smartAlbumCounts[smart],
            isSelected: selectedSmartAlbum == smart,
            onTap: () => onSmartAlbumSelected(smart),
          ),
    ];
    // The shared library is the one view as wide as All photos, so it comes
    // right after it rather than among the albums.
    final sharedRows = rowsFor((smart) => smart == SmartAlbum.sharedLibrary);
    final smartRows = rowsFor((smart) => smart != SmartAlbum.sharedLibrary);
    // The smart rows sit right under the system albums and To-Do, which lead
    // the list.
    final systemCount = albums.takeWhile((a) => a.isSystem || a.isInbox).length;
    final hint = TextStyle(
      fontSize: 13,
      color: colorScheme.onSurface.withValues(alpha: 0.4),
    );
    final hintPadding = EdgeInsets.symmetric(
      horizontal: tokens.spacingSm + tokens.spacingXs,
      vertical: tokens.spacingXs,
    );

    // With no album list to sit in, the smart rows follow All photos, and
    // a loader, an error or the empty hint follows them. Empty while the
    // albums or shared albums are listed.
    final hasAnyAlbums = albums.isNotEmpty || sharedAlbums.isNotEmpty;
    final status = [
      if (isLoading || error != null || !hasAnyAlbums) ...[
        ...sharedRows,
        ...smartRows,
      ],
      if (isLoading)
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingSm + tokens.spacingXs,
          ),
          child: const Center(child: QuarkLoader(size: 20)),
        )
      else if (error != null)
        Padding(
          padding: hintPadding,
          child: Text(error, style: hint),
        )
      else if (!hasAnyAlbums)
        Padding(
          padding: hintPadding,
          child: Text('No albums yet', style: hint),
        ),
    ];

    final ownCount = sharedRows.length + albums.length + smartRows.length;
    final sharedSectionCount = sharedAlbums.isEmpty
        ? 0
        : 1 + sharedAlbums.length;
    Widget listWith(ScrollController? controller) => ListView.builder(
      controller: controller,
      padding: EdgeInsets.zero,
      shrinkWrap: shrinkWrap,
      // Already inside an outer scroll view when shrink-wrapped; a nested
      // scrollable on the same axis would fight it for drag gestures.
      physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
      itemCount: ownCount + sharedSectionCount,
      itemBuilder: (context, row) {
        if (row >= ownCount) {
          final sharedIndex = row - ownCount;
          if (sharedIndex == 0) {
            return Padding(
              key: const ValueKey('album_sidebar_shared_heading'),
              padding: EdgeInsets.fromLTRB(
                tokens.spacingSm + tokens.spacingXs,
                tokens.spacingMd,
                tokens.spacingSm + tokens.spacingXs,
                tokens.spacingXs,
              ),
              child: Text(
                'Shared with me',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: tokens.mutedForeground,
                ),
              ),
            );
          }
          final album = sharedAlbums[sharedIndex - 1];
          return AlbumTreeTile(
            album: album,
            selectedAlbumId: selectedAlbumId,
            expandedIds: expandedIds,
            onSelected: onAlbumSelected,
            onToggleExpanded: onToggleExpanded,
            coverBuilder: coverBuilder,
            isCarrying: isCarrying,
            onPhotosDropped: onPhotosDropped,
          );
        }
        if (row < sharedRows.length) return sharedRows[row];
        final index = row - sharedRows.length;
        if (index >= systemCount && index < systemCount + smartRows.length) {
          return smartRows[index - systemCount];
        }
        final album =
            albums[index < systemCount ? index : index - smartRows.length];
        return AlbumTreeTile(
          album: album,
          selectedAlbumId: selectedAlbumId,
          expandedIds: expandedIds,
          onSelected: onAlbumSelected,
          onToggleExpanded: onToggleExpanded,
          onMenu: album.isSystem ? null : onAlbumMenu,
          coverBuilder: coverBuilder,
          isCarrying: isCarrying,
          onPhotosDropped: onPhotosDropped,
          systemIcon: album.isInbox
              ? QuarkIcons.pending_actions_outlined
              : album.isCollection
              ? QuarkIcons.filter_active
              : album.isSystem
              ? (album.isFavorites
                    ? QuarkIcons.star
                    : QuarkIcons.pending_actions_outlined)
              : null,
        );
      },
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: shrinkWrap ? MainAxisSize.min : MainAxisSize.max,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingSm + tokens.spacingXs,
            vertical: tokens.spacingXs + tokens.spacingXs / 2,
          ),
          child: Row(
            children: [
              AlbumSidebarSectionToggle(
                isExpanded: isSectionExpanded,
                onToggle: onToggleSection,
              ),
              const Spacer(),
              if (onSortChanged != null)
                AlbumSidebarSortButton(sort: sort, onChanged: onSortChanged),
              AlbumSidebarCreateButton(
                onCreateAlbum: onCreateAlbum,
                onCreateCollection: onCreateCollection,
              ),
            ],
          ),
        ),
        if (onPhotosDroppedOnNew != null && (isCarrying || newAlbum != null))
          AlbumSidebarNewAlbum(
            album: isCarrying ? null : newAlbum,
            onDropped: onPhotosDroppedOnNew,
            nameProblem: newAlbumNameProblem,
            onNamed: (name) => onNewAlbumNamed?.call(name),
          ),
        if (isSectionExpanded || isCarrying) ...[
          if (onAllPhotosSelected != null)
            AlbumSidebarViewTile(
              isFaded: isCarrying,
              rowKey: const ValueKey('album_sidebar_all_photos'),
              icon: QuarkIcons.photo_library,
              label: 'All photos',
              isSelected:
                  selectedAlbumId == null &&
                  selectedSmartAlbum == null &&
                  !showsOtherView,
              onTap: onAllPhotosSelected,
            ),
          if (status.isEmpty && shrinkWrap)
            listWith(null)
          else if (status.isEmpty)
            Expanded(
              child: DragEdgeScroll(
                isActive: isCarrying,
                builder: (context, controller) => listWith(controller),
              ),
            )
          else if (shrinkWrap)
            ...status
          // Scrolls in a short pane, as the album list would (#4187).
          else
            Expanded(
              child: ListView(padding: EdgeInsets.zero, children: status),
            ),
        ],
        SizedBox(height: tokens.spacingSm),
        Divider(height: 1, color: colorScheme.outline.withValues(alpha: 0.5)),
      ],
    );
  }
}
