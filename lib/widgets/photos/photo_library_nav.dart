import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/widgets/photos/album_name_dialog.dart';
import 'package:quark/widgets/photos/photo_thumbnail.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Photos page's library navigation: the package's
/// [PhotoLibrarySidebar] fed from a [PhotosController], with All photos, the
/// Shared library while the household has one (#4181), the categories, the links to the archive and the private collection
/// ([onOpenCollection], #4487), to Locations ([onOpenLocations], #3557) and
/// to Trips ([onOpenTrips], #4187), the media type views ([onShowMediaType],
/// #4178) that hold something, the album tree, and Recently added and
/// Recently deleted under the system albums (#4180).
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
    this.onOpenLocations,
    this.onOpenTrips,
    this.sizeControl,
    this.onShowSmartAlbum,
    this.onShowMediaType,
    this.showsRecentlyDeleted = false,
    this.recentlyDeletedCount,
    this.onPhotosDropped,
    this.onPhotosDroppedOnNew,
    this.onNewAlbumNamed,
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

  /// Opens the Locations view, the library on a map, after [onPicked]. Null
  /// leaves its link out, as while the photo map is off. Shown only beside
  /// the collections, so only with [onOpenCollection].
  final VoidCallback? onOpenLocations;

  /// Opens the trips, after [onPicked]. Null leaves its link out, as while
  /// the photo map is off. Shown only beside the collections, so only with
  /// [onOpenCollection].
  final VoidCallback? onOpenTrips;

  /// The grid-size control at the top, or null for none.
  final Widget? sizeControl;

  /// Shows a smart album. Null leaves their rows out.
  final ValueChanged<SmartAlbum>? onShowSmartAlbum;

  /// Shows a media type view, before [onPicked]. Null leaves the Media types
  /// section out.
  final ValueChanged<PhotoMediaType>? onShowMediaType;

  /// Whether Recently deleted has a row; Recently added always does, given
  /// [onShowSmartAlbum].
  final bool showsRecentlyDeleted;

  /// How many photos the trash holds, beside Recently deleted, or null for
  /// no count.
  final int? recentlyDeletedCount;

  /// Called with an album and the photos dropped on it (#5876). Null takes
  /// none.
  final void Function(AlbumItem album, PhotoCarry photos)? onPhotosDropped;

  /// Called with the photos dropped on New album. Null leaves it out.
  final ValueChanged<PhotoCarry>? onPhotosDroppedOnNew;

  /// Called with the name for [PhotosController.namingAlbum].
  final ValueChanged<String>? onNewAlbumNamed;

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
              onLocations: onOpenLocations == null
                  ? null
                  : () {
                      onPicked?.call();
                      onOpenLocations!();
                    },
              onTrips: onOpenTrips == null
                  ? null
                  : () {
                      onPicked?.call();
                      onOpenTrips();
                    },
            ),
      mediaTypes: onShowMediaType == null
          ? null
          : PhotoMediaTypeList(
              counts: c.mediaTypeCounts.counts,
              selected: c.mediaType,
              isPending: c.mediaTypeCounts.pending > 0,
              onSelected: (type) {
                onShowMediaType!(type);
                onPicked?.call();
              },
            ),
      albums: AlbumSidebar(
        albums: c.albums,
        sharedAlbums: c.sharedAlbums,
        isLoading: c.albumsLoading,
        expandedIds: c.expandedAlbumIds,
        shrinkWrap: QuarkSplitView.isCollapsed(context),
        selectedAlbumId: c.selectedAlbumId,
        showsOtherView: c.mediaType != null,
        onAllPhotosSelected: () => _show(null),
        smartAlbums: [
          if (c.sharedLibrary.enabled) SmartAlbum.sharedLibrary,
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
        // Called only for an album with a cover, which has a URL.
        coverBuilder: (context, album) =>
            PhotoThumbnail(url: c.albumCoverUrl(album.id)),
        isSectionExpanded: c.albumsSectionExpanded,
        onToggleSection: c.toggleAlbumsSectionExpanded,
        isCarrying: c.isCarryingPhotos,
        onPhotosDropped: onPhotosDropped,
        onPhotosDroppedOnNew: onPhotosDroppedOnNew,
        newAlbum: c.namingAlbum,
        newAlbumNameProblem: (name) => AlbumNameDialog.problemWith(
          name,
          isNameTaken: (name) =>
              c.albumNameTaken(name, except: c.namingAlbum?.id),
        ),
        onNewAlbumNamed: onNewAlbumNamed,
      ),
    );
  }
}
