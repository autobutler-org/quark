import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/models/photo_visibility.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Photos page's library navigation: the package's
/// [PhotoLibrarySidebar] fed from a [PhotosController], with All photos, the
/// categories, the links to the archive and the private collection
/// ([onOpenCollection], #4487), Trips when the account lets Photos use where
/// its photos were taken ([onOpenTrips], #4187), the album tree, and Recently
/// added and Recently deleted under the system albums (#4180).
///
/// A wide window shows it as the split view's pane, with the grid-size
/// [sizeControl] at the top. A phone shows it in a `PhotoLibrarySheet`
/// instead of stacking it above the grid, which pushed the first photo
/// halfway down the screen (#4149).
///
/// It reads [controller] when it builds; whoever shows it rebuilds it when
/// the controller changes.
///
/// Key prefixes: none of its own; the sidebar's parts carry theirs.
///
/// ```dart
/// PhotoLibraryNav(
///   controller: controller,
///   onShowAlbum: showAlbum,
///   onCreateAlbum: createAlbum,
///   onAlbumMenu: showAlbumActions,
///   onShowSmartAlbum: showSmartAlbum,
///   showsRecentlyDeleted: true,
///   recentlyDeletedCount: recentlyDeleted.count,
/// );
/// ```
class PhotoLibraryNav extends StatelessWidget {
  /// Creates the navigation over [controller].
  const PhotoLibraryNav({
    required this.controller,
    required this.onShowAlbum,
    required this.onCreateAlbum,
    required this.onAlbumMenu,
    this.onCreateCollection,
    this.onPicked,
    this.onOpenCollection,
    this.onOpenTrips,
    this.sizeControl,
    this.onShowSmartAlbum,
    this.showsRecentlyDeleted = false,
    this.recentlyDeletedCount,
    super.key,
  });

  /// Where the library and its albums come from.
  final PhotosController controller;

  /// Shows the album with this id, or All photos for null.
  final ValueChanged<int?> onShowAlbum;

  /// Starts making a new top-level album.
  final VoidCallback onCreateAlbum;

  /// Opens an album's menu at a global position.
  final void Function(AlbumItem album, Offset position) onAlbumMenu;

  /// Starts making a rule-based collection (#3570). Null leaves the button
  /// out.
  final VoidCallback? onCreateCollection;

  /// Fires after All photos, a category or an album is picked, after the
  /// pick itself. The sheet closes here.
  final VoidCallback? onPicked;

  /// Opens the archive or the private collection, after [onPicked]. Null
  /// leaves both links out, for a library the Quark does not hold.
  final ValueChanged<PhotoMark>? onOpenCollection;

  /// Opens the trips, after [onPicked]. Shown beside the collection links
  /// only while the controller says the account has trips to show
  /// ([PhotosController.showsTrips]); null leaves it out.
  final VoidCallback? onOpenTrips;

  /// The grid-size control at the top, or null for none.
  final Widget? sizeControl;

  /// Shows a smart album. Null leaves their rows out.
  final ValueChanged<SmartAlbum>? onShowSmartAlbum;

  /// Whether Recently deleted has a row; Recently added always does, given
  /// [onShowSmartAlbum].
  final bool showsRecentlyDeleted;

  /// How many photos the trash holds, beside Recently deleted, or null for
  /// no count.
  final int? recentlyDeletedCount;

  void _show(int? albumId) {
    onShowAlbum(albumId);
    onPicked?.call();
  }

  void _open(PhotoMark collection) {
    onPicked?.call();
    onOpenCollection?.call(collection);
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final onOpenTrips = this.onOpenTrips;
    return PhotoLibrarySidebar(
      sizeControl: sizeControl,
      categories: c.showsCategories
          ? PhotoCategoryList(
              categories: c.categories,
              selectedId: c.selectedCategory.name,
              expanded: c.categoriesExpanded,
              onToggleExpanded: c.toggleCategoriesExpanded,
              onSelected: (id) {
                c.selectCategory(PhotoCategory.values.byName(id));
                onPicked?.call();
              },
            )
          : null,
      collections: onOpenCollection == null
          ? null
          : PhotoCollectionLinks(
              onArchive: () => _open(PhotoMark.archived),
              onPrivate: () => _open(PhotoMark.private),
              onTrips: onOpenTrips == null || !c.showsTrips
                  ? null
                  : () {
                      onPicked?.call();
                      onOpenTrips();
                    },
            ),
      albums: AlbumSidebar(
        albums: c.albums,
        isLoading: c.albumsLoading,
        expandedIds: c.expandedAlbumIds,
        shrinkWrap: QuarkSplitView.isCollapsed(context),
        selectedAlbumId: c.selectedAlbumId,
        onAllPhotosSelected: () => _show(null),
        smartAlbums: [
          SmartAlbum.recentlyAdded,
          if (showsRecentlyDeleted) SmartAlbum.recentlyDeleted,
        ],
        smartAlbumCounts: {
          SmartAlbum.recentlyAdded: ?c.recentlyAddedCount,
          SmartAlbum.recentlyDeleted: ?recentlyDeletedCount,
        },
        selectedSmartAlbum: c.smartAlbum,
        onSmartAlbumSelected: onShowSmartAlbum == null
            ? null
            : (smart) {
                onShowSmartAlbum!(smart);
                onPicked?.call();
              },
        onAlbumSelected: (item) => _show(item.id),
        onToggleExpanded: c.toggleAlbumExpanded,
        onCreateAlbum: onCreateAlbum,
        onCreateCollection: onCreateCollection,
        onAlbumMenu: onAlbumMenu,
        sort: c.albumSort,
        onSortChanged: c.setAlbumSort,
        isSectionExpanded: c.albumsSectionExpanded,
        onToggleSection: c.toggleAlbumsSectionExpanded,
      ),
    );
  }
}
