import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/widgets/photos/photo_library_nav.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The library picker a phone shows in a bottom sheet in place of the
/// sidebar (#4149): a [PhotoLibraryNav] that follows [controller] while it
/// is open and closes once the user picks All photos, a category or an
/// album.
///
/// The sheet is a route of its own, outside the page that owns
/// [controller], and a pick changes the URL, which hands the new album to the
/// controller while the page rebuilds. The sheet is still on screen then,
/// sliding away, so a change that arrives mid-build is rebuilt after the
/// frame instead of during it, where Flutter refuses it.
///
/// Key prefixes: none of its own; the sidebar's parts carry theirs.
///
/// ```dart
/// PhotoLibrarySheet.show(
///   context,
///   controller: controller,
///   onShowAlbum: showAlbum,
///   onCreateAlbum: createAlbum,
///   onAlbumMenu: showAlbumActions,
/// );
/// ```
class PhotoLibrarySheet extends StatefulWidget {
  /// Creates the sheet's body over [controller].
  const PhotoLibrarySheet({
    required this.controller,
    required this.onShowAlbum,
    required this.onCreateAlbum,
    required this.onAlbumMenu,
    this.onCreateCollection,
    this.onShowSmartAlbum,
    this.onShowMediaType,
    this.showsRecentlyDeleted = false,
    this.recentlyDeletedCount,
    this.onOpenCollection,
    this.onOpenLocations,
    this.onOpenTrips,
    super.key,
  });

  /// Shows the picker as a bottom sheet titled "Library".
  static Future<void> show(
    BuildContext context, {
    required PhotosController controller,
    required ValueChanged<int?> onShowAlbum,
    required VoidCallback onCreateAlbum,
    required void Function(AlbumItem album, Offset position) onAlbumMenu,
    VoidCallback? onCreateCollection,
    ValueChanged<SmartAlbum>? onShowSmartAlbum,
    ValueChanged<PhotoMediaType>? onShowMediaType,
    bool showsRecentlyDeleted = false,
    int? recentlyDeletedCount,
    ValueChanged<PhotoMark>? onOpenCollection,
    VoidCallback? onOpenLocations,
    VoidCallback? onOpenTrips,
  }) => showQuarkSheet<void>(
    context,
    title: 'Library',
    // The sidebar pads itself.
    scrollable: false,
    builder: (_) => PhotoLibrarySheet(
      controller: controller,
      onShowAlbum: onShowAlbum,
      onCreateAlbum: onCreateAlbum,
      onAlbumMenu: onAlbumMenu,
      onCreateCollection: onCreateCollection,
      onShowSmartAlbum: onShowSmartAlbum,
      onShowMediaType: onShowMediaType,
      showsRecentlyDeleted: showsRecentlyDeleted,
      recentlyDeletedCount: recentlyDeletedCount,
      onOpenCollection: onOpenCollection,
      onOpenLocations: onOpenLocations,
      onOpenTrips: onOpenTrips,
    ),
  );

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

  /// Passed through to [PhotoLibraryNav.onShowSmartAlbum].
  final ValueChanged<SmartAlbum>? onShowSmartAlbum;

  /// Passed through to [PhotoLibraryNav.onShowMediaType].
  final ValueChanged<PhotoMediaType>? onShowMediaType;

  /// Passed through to [PhotoLibraryNav.showsRecentlyDeleted].
  final bool showsRecentlyDeleted;

  /// Passed through to [PhotoLibraryNav.recentlyDeletedCount].
  final int? recentlyDeletedCount;

  /// Opens the archive or the private collection, once the sheet has
  /// closed. Null leaves both links out.
  final ValueChanged<PhotoMark>? onOpenCollection;

  /// Opens the Locations view (#3557), once the sheet has closed. Null
  /// leaves its link out.
  final VoidCallback? onOpenLocations;

  /// Passed through to [PhotoLibraryNav.onOpenTrips].
  final VoidCallback? onOpenTrips;

  @override
  State<PhotoLibrarySheet> createState() => _PhotoLibrarySheetState();
}

class _PhotoLibrarySheetState extends State<PhotoLibrarySheet> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(PhotoLibrarySheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    oldWidget.controller.removeListener(_changed);
    widget.controller.addListener(_changed);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    final binding = SchedulerBinding.instance;
    if (binding.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      setState(() {});
      return;
    }
    binding.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: PhotoLibraryNav(
        controller: widget.controller,
        onShowAlbum: widget.onShowAlbum,
        onCreateAlbum: widget.onCreateAlbum,
        onAlbumMenu: widget.onAlbumMenu,
        onCreateCollection: widget.onCreateCollection,
        onShowSmartAlbum: widget.onShowSmartAlbum,
        onShowMediaType: widget.onShowMediaType,
        showsRecentlyDeleted: widget.showsRecentlyDeleted,
        recentlyDeletedCount: widget.recentlyDeletedCount,
        onOpenCollection: widget.onOpenCollection,
        onOpenLocations: widget.onOpenLocations,
        onOpenTrips: widget.onOpenTrips,
        onPicked: () => Navigator.of(context).pop(),
      ),
    );
  }
}
