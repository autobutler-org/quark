import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/trip_controller.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/overlay_history.dart';
import 'package:quark/utils/photo_grid_config.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/photos/album_name_dialog.dart';
import 'package:quark/widgets/photos/photo_thumbnail.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One trip's photos, oldest first (#4187): a drill-down from Trips at
/// `/photos/trips/<id>`, so it has a back button rather than the drawer.
///
/// The bar renames the trip, hides it from Trips or shows it again, and
/// saves it as a normal album of pointers to its photos. A trip is a view:
/// none of these moves a file. A tap opens a photo in the viewer.
class PhotoTripPage extends StatefulWidget {
  /// Creates the page for the trip [tripId].
  const PhotoTripPage({required this.tripId, this.controller, super.key});

  /// The day the trip started, its id.
  final String tripId;

  /// Overrides the controller, for a test. Null uses the real services.
  final TripController? controller;

  @override
  State<PhotoTripPage> createState() => _PhotoTripPageState();
}

class _PhotoTripPageState extends State<PhotoTripPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final TripController _controller =
      widget.controller ?? TripController(tripId: widget.tripId);
  bool _opening = false;

  @override
  Future<void> refresh() => _controller.load();

  Future<void> _open(int index) async {
    if (_opening) return;
    _opening = true;
    try {
      final (bytes, name, relPath, serial) = await _controller.loadPhotoAt(
        index,
      );
      if (!mounted) return;
      final count = _controller.photos.length;
      await pushWithBrowserBack<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => ImageViewerPage(
            bytes: bytes,
            name: name,
            relPath: relPath,
            serial: serial,
            initialIndex: index,
            imageCount: count,
            totalCount: count,
            getImageCount: () async => count,
            onLoadImage: _controller.loadPhotoAt,
          ),
        ),
      );
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'open the photo'));
    } finally {
      _opening = false;
    }
  }

  Future<void> _rename() async {
    final name = await AlbumNameDialog.show(
      context,
      title: 'Rename trip',
      initial: _controller.title,
    );
    if (name == null) return;
    await _run(() => _controller.rename(name), 'rename the trip');
  }

  Future<void> _toggleHidden() async {
    final hidden = !(_controller.trip?.hidden ?? false);
    final done = await _run(
      () => _controller.setHidden(hidden),
      hidden ? 'hide the trip' : 'show the trip',
    );
    if (mounted && done) {
      showMessage(
        context,
        hidden ? 'Hidden from Trips.' : 'Shown in Trips again.',
      );
    }
  }

  Future<void> _saveAsAlbum() async {
    final name = await AlbumNameDialog.show(
      context,
      title: 'Save as album',
      initial: _controller.title,
    );
    if (name == null || !mounted) return;
    try {
      final outcome = await _controller.saveAsAlbum(name);
      if (!mounted) return;
      showMessage(
        context,
        outcome.failed == 0
            ? 'Saved ${outcome.done} '
                  '${outcome.done == 1 ? 'photo' : 'photos'} to "$name".'
            : Errors.couldNot(
                'add ${outcome.failed} of ${outcome.total} photos to "$name"',
              ),
      );
    } catch (e) {
      if (mounted) showMessage(context, Errors.album(e, 'save the album'));
    }
  }

  /// Runs a change to the trip, and words a failure as [action]. Answers
  /// whether it went through.
  Future<bool> _run(Future<void> Function() change, String action) async {
    try {
      await change();
      return true;
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, action));
      return false;
    }
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final columns = PhotoGridConfig.columnsFor(
      QuarkSplitView.contentWidthOf(context, isSidebarCollapsed: true),
      PhotoGridConfig.defaultColumns,
    );
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final c = _controller;
        final trip = c.trip;
        final error = c.error;
        final hidden = trip?.hidden ?? false;
        final actionsOn = trip != null && !c.isBusy;
        return Scaffold(
          key: const ValueKey('photo_trip_page'),
          appBar: ChromeAppBar(
            title: Text(c.title),
            actions: [
              QuarkBarIconButton(
                key: const ValueKey('photo_trip_rename'),
                icon: QuarkIcons.edit_outlined,
                tooltip: 'Rename',
                onPressed: actionsOn ? _rename : null,
              ),
              QuarkBarIconButton(
                key: const ValueKey('photo_trip_hide'),
                icon: hidden
                    ? QuarkIcons.visibility
                    : QuarkIcons.visibility_off,
                tooltip: hidden ? 'Show in Trips' : 'Hide from Trips',
                onPressed: actionsOn ? _toggleHidden : null,
              ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: manualRefresh,
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.all(QuarkTokens.of(context).spacingSm),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: QuarkBarChip(
                        key: const ValueKey('photo_trip_save_album'),
                        icon: QuarkIcons.photo_album_outlined,
                        label: 'Save as album',
                        tooltip: 'Save these photos as an album',
                        onPressed: actionsOn ? _saveAsAlbum : null,
                      ),
                    ),
                  ),
                ),
                PhotoGrid(
                  photos: c.photos,
                  crossAxisCount: columns,
                  selectedIds: const {},
                  selectionMode: false,
                  isLoading: isInitialLoad || c.isLoading,
                  error: error == null
                      ? null
                      : Errors.message(error, 'load the trip'),
                  hasMore: false,
                  isLoadingMore: false,
                  emptyState: const EmptyStateWidget(
                    icon: QuarkIcons.location_on_outlined,
                    headline: 'No photos on this trip',
                    subtext: 'Its photos may have moved or been deleted.',
                  ),
                  thumbnailBuilder: (context, photo) => PhotoThumbnail(
                    url: c.thumbnailUrl(photo.id),
                    path: c.thumbnailSource(photo.id)?.path,
                    serial: c.thumbnailSource(photo.id)?.serial,
                  ),
                  onTap: _open,
                  onLongPress: _open,
                  longPressOpensMenu: false,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
