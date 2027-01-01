import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/cast_controller.dart';
import 'package:quark/utils/kept_albums_text.dart';
import 'package:quark/controllers/kept_albums_controller.dart';
import 'package:quark/controllers/look_back_controller.dart';
import 'package:quark/controllers/photo_comment_summaries_controller.dart';
import 'package:quark/controllers/photo_dates_controller.dart';
import 'package:quark/controllers/photo_edit_clipboard.dart';
import 'package:quark/controllers/photo_tags_controller.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/controllers/recently_deleted_controller.dart';
import 'package:quark/controllers/save_to_phone_controller.dart';
import 'package:quark/controllers/sidebar_controller.dart';
import 'package:quark/models/download_strip.dart';
import 'package:quark/models/montage_photo.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/pages/animation_editor_page.dart';
import 'package:quark/pages/collage_editor_page.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/slideshow_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/montage_config.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/controllers/file_browser_controller.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/photo_edit_dialogs.dart';
import 'package:quark/utils/file_viewer_actions.dart'
    show downloadViewedPhotoAsJpeg, flippedLocationDownload;
import 'package:quark/services/photo_jpeg_download.dart'
    show downloadsAsJpeg, offersJpegDownload, otherFormatDownloadLabel;
import 'package:quark/utils/overlay_history.dart';
import 'package:quark/utils/photo_grid_config.dart';
import 'package:quark/utils/photo_date_copy.dart';
import 'package:quark/utils/photo_mark_copy.dart';
import 'package:quark/utils/trash_config.dart';
import 'package:quark/utils/quark_widget_items.dart';
import 'package:quark/widgets/cast/cast_sheet.dart';
import 'package:quark/widgets/device_upload_picker.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/photos/add_to_album_sheet.dart';
import 'package:quark/widgets/photos/album_actions_menu.dart';
import 'package:quark/widgets/photos/album_share_sheet_host.dart';
import 'package:quark/widgets/photos/guest_upload_sheet_host.dart';
import 'package:quark/widgets/photos/export/export_photos_dialog.dart';
import 'package:quark/widgets/photos/show_photo_location_dialog.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/shared_library_copy.dart';
import 'package:quark/widgets/sharing/show_share_sheet.dart';
import 'package:quark/widgets/photos/library_photo_menu.dart';
import 'package:quark/widgets/photos/album_item_menu.dart';
import 'package:quark/widgets/photos/album_name_dialog.dart';
import 'package:quark/widgets/photos/date/adjust_photo_dates_dialog.dart';
import 'package:quark/widgets/photos/auto_add_dialog.dart';
import 'package:quark/widgets/photos/collection_dialog.dart';
import 'package:quark/widgets/photos/convert_collection_dialog.dart';
import 'package:quark/widgets/photos/export/export_folder_dialog.dart';
import 'package:quark/widgets/photos/album_picker_sheet.dart';
import 'package:quark/widgets/photos/delete_album_dialog.dart';
import 'package:quark/widgets/photos/keep_album_dialog.dart';
import 'package:quark/widgets/photos/phone_backup_offer_card.dart';
import 'package:quark/widgets/photos/phone_backup_pending_line.dart';
import 'package:quark/widgets/photos/phone_backup_status_line.dart';
import 'package:quark/widgets/photos/photo_comments_sheet_host.dart';
import 'package:quark/widgets/photos/photo_filter_sheet.dart';
import 'package:quark/widgets/photos/photo_folders_note.dart';
import 'package:quark/widgets/photos/photo_library_nav.dart';
import 'package:quark/widgets/photos/photo_library_sheet.dart';
import 'package:quark/widgets/photos/photo_sort_button.dart';
import 'package:quark/widgets/photos/photo_tag_sheet.dart';
import 'package:quark/widgets/photos/photo_tags_manage_sheet.dart';
import 'package:quark/widgets/photos/photo_thumbnail.dart';
import 'package:quark/widgets/photos/photos_bar_bottom.dart';
import 'package:quark/widgets/photos/photos_empty_state.dart';
import 'package:quark/widgets/photos/export/photo_export_sheet.dart';
import 'package:quark/widgets/photos/photos_search_bar.dart';
import 'package:quark/widgets/photos/remove_from_album_dialog.dart';
import 'package:quark/widgets/photos/review_window_dialog.dart';
import 'package:quark/widgets/photos/save_to_phone/save_to_phone_dialog.dart';
import 'package:quark/widgets/upload_drop_zone.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Photos page: the photo library as a grid, filtered by album, by a
/// search for a file name, and by the account's favorites and tags (#3567),
/// with upload. A selection is tagged from the selection bar, and the tags
/// are renamed and removed from the filter's "Manage tags". Recently added and Recently deleted
/// sit in the sidebar under the system albums (#4180); the second is the
/// trash's photos, each to restore or delete for good.
class PhotosPage extends StatefulWidget {
  const PhotosPage({
    this.album,
    this.controller,
    this.recentlyDeleted,
    this.photoTags,
    this.photoComments,
    this.lookBack,
    this.playVideo = ImageViewerPage.pushVideoPlayer,
    super.key,
  });

  /// Plays a video tapped in the grid or reached in the viewer (#3428); by
  /// default, pushes the video player. A test passes a recorder.
  final Future<void> Function(BuildContext context, Uri url, String name)
  playVideo;

  /// A controller to show instead of the page's own, so a test can count the
  /// refreshes it asks for. The page disposes it either way.
  @visibleForTesting
  final PhotosController? controller;

  /// A Recently deleted controller to show instead of the page's own, for a
  /// test. The page disposes it either way.
  @visibleForTesting
  final RecentlyDeletedController? recentlyDeleted;

  /// A tags controller to show instead of the page's own, for a test. The
  /// page disposes it either way.
  @visibleForTesting
  final PhotoTagsController? photoTags;

  /// A comment counts controller to show instead of the page's own, for a
  /// test. The page disposes it either way.
  @visibleForTesting
  final PhotoCommentSummariesController? photoComments;

  /// A look-back controller to show instead of the page's own, for a test.
  /// The page disposes it either way.
  @visibleForTesting
  final LookBackController? lookBack;

  /// The `?album=` query naming the album the grid shows — a name path or an
  /// id, see `resolveAlbumLink` — or null for All photos. Albums open in
  /// place rather than on a page of their own (#1916).
  final String? album;

  @override
  State<PhotosPage> createState() => PhotosPageState();
}

class PhotosPageState extends State<PhotosPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  /// Whether this page shows Demo mode's sample library (#1746). Read once:
  /// Settings is its own route, so flipping the switch there builds a fresh
  /// page on the way back.
  final bool _demo = AppSettings.instance.demoMode.value;

  late final PhotosController _controller =
      widget.controller ??
      (_demo ? PhotosController.demo() : PhotosController());

  /// The trash's photos for Recently deleted. Demo mode never asks a Quark,
  /// so it has no row and is never refreshed.
  late final RecentlyDeletedController _deleted =
      widget.recentlyDeleted ?? RecentlyDeletedController();

  /// The account's tags (#3567), for the filter, the filter bar's names and
  /// tagging the selection. Listed the first time one of those needs them,
  /// and again on `photo_tags_changed` once they have been. Demo mode keeps
  /// sample tags on the device.
  late final PhotoTagsController _tags =
      widget.photoTags ??
      (_demo ? PhotoTagsController.demo() : PhotoTagsController());

  /// The comment counts on a shared album's photos (#4182), shown as a badge
  /// on each. It follows the album on screen and counts nothing elsewhere.
  late final PhotoCommentSummariesController _comments =
      widget.photoComments ?? PhotoCommentSummariesController();

  /// Corrects the capture dates of the selection, and undoes it (#4174).
  final PhotoDatesController _dates = PhotoDatesController();

  /// The look-back at this day in earlier years (#3497), above the
  /// library's grid. Demo mode's samples have no capture dates on a Quark,
  /// so it never asks.
  late final LookBackController _lookBack =
      widget.lookBack ?? LookBackController();

  /// Every controller the page rebuilds for.
  late final Listenable _listenable = Listenable.merge([
    _controller,
    _deleted,
    _tags,
    // Locations and Trips come and go with the photo map setting (#4277).
    AppSettings.instance.photoMapEnabled,
    // Cross-app Trash button follows the files grant (#4119).
    AppSettings.instance.apps,
    _lookBack,
    // Cast shows once the Quark has found a TV (#4191).
    CastController.instance,
  ]);

  /// Guards [_openPhoto], so a second tap while the bytes are still
  /// downloading cannot push a second viewer.
  bool _isOpeningPhoto = false;

  /// Whether the search strip is showing (#2059). Closing it ends the search.
  bool _searchOpen = false;

  /// The Days grid's scroll view. The Months and Years levels each scroll
  /// their own, since a zoom swaps one view for another (#4173).
  final ScrollController _scrollController = ScrollController();
  final ScrollController _monthsScrollController = ScrollController();
  final ScrollController _yearsScrollController = ScrollController();

  /// The Days grid and the Months list, to jump through. A new key each time
  /// the level changes, so a view still fading out never shares one with the
  /// view replacing it.
  GlobalKey<PhotoGridState> _gridKey = GlobalKey();
  GlobalKey<PhotoMonthsViewState> _monthsKey = GlobalKey();

  /// Which photo of the timeline is at the top of the Days grid, where the
  /// scrubber's thumb sits. Only the scrubber listens, so a scroll never
  /// rebuilds the page (#4494).
  final ValueNotifier<int> _topPhoto = ValueNotifier(0);

  /// The timeline photo index anchored by a scrubber or month jump, kept
  /// across sparse page loads so expanding placeholders above it into day
  /// headers does not push the target off-screen. Cleared on manual scroll or
  /// view changes.
  int? _anchoredPhoto;

  /// True while [_jumpGridTo] moves [_scrollController] programmatically, so
  /// [_onScroll] does not clear [_anchoredPhoto] or overwrite [_topPhoto].
  bool _isProgrammaticJump = false;
  bool _realignScheduled = false;
  int _seenSparseLoadVersion = 0;

  /// Bumped on every zoom transition or view change so a superseded [_zoomTo]
  /// post-frame callback is ignored.
  int _zoomGeneration = 0;
  (
    int?,
    SmartAlbum?,
    PhotoMediaType?,
    PhotoCategory,
    PhotoSortField,
    PhotoSortOrder,
  )?
  _viewKey;

  /// The wide layout's library sidebar, kept per device (#4294).
  final _libraryPane = SidebarController(
    'photos_library',
    defaultWidth: QuarkSplitView.defaultSidebarWidth,
  );

  /// Whether the hidden library sidebar shows for a drag, and the timer that
  /// keeps it a moment after, for the album's new count to be seen (#5876).
  bool _libraryPeeks = false;
  Timer? _peekTimer;

  /// Whether a phone's upload button shows: it fades while the grid scrolls
  /// down and comes back on the way up (#4150).
  bool _fabVisible = true;
  double _lastScrollOffset = 0;
  StreamSubscription<void>? _eventSub;
  StreamSubscription<FileEvent>? _trashSub;

  @override
  void initState() {
    super.initState();
    EventsService.instance.start();
    // A photo deleted, moved or uploaded anywhere, the duplicates view
    // underneath this page included, or a sharing change. This page's own
    // upload reloads once it finishes. A reconnect arrives as a resync, so it
    // needs no listener of its own. A burst of them, from a conversion job, a
    // restore or a dropped socket, reloads once rather than once per event
    // (#3448).
    _eventSub = EventsService.instance.listingChanges.listen((_) {
      // An upload and an action on the selection each reload once when they
      // finish, rather than once per photo they changed (#4154).
      if (!_controller.isUploading && !_controller.isActingOnSelection) {
        manualRefresh();
      }
    });
    if (!_demo) {
      _trashSub = EventsService.instance.events.listen((evt) {
        if (evt.kind == 'trash_changed' && !_controller.isActingOnSelection) {
          unawaited(_deleted.refresh());
        }
        // Another of this account's sessions, or this one, changed its tags.
        if (evt.kind == 'photo_tags_changed') unawaited(_tagsChanged());
      });
    }
    _scrollController.addListener(_onScroll);
    _libraryPane.addListener(_onLibraryPaneChanged);
    _viewKey = (
      _controller.selectedAlbumId,
      _controller.smartAlbum,
      _controller.mediaType,
      _controller.selectedCategory,
      _controller.sortField,
      _controller.sortOrder,
    );
    _seenSparseLoadVersion = _controller.sparseLoadVersion;
    _controller.addListener(_onControllerChanged);
    _comments.addListener(_onCommentCountsChanged);
    _controller.showAlbumLink(widget.album);
  }

  /// go_router keeps this State when only the query changes, so a new
  /// `?album=` arrives here.
  @override
  void didUpdateWidget(PhotosPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.album != oldWidget.album) {
      _controller.showAlbumLink(widget.album);
      // Another spelling of the album already showing changes nothing in the
      // controller, so nothing else would rewrite it.
      _scheduleAlbumUrlSync();
    }
  }

  bool _albumUrlSyncScheduled = false;

  /// Points the URL at [PhotosController.albumLink] after the frame, once
  /// the controller has changed: a link by id or in another case resolving,
  /// the add-photos round trip leaving and returning to the album, and the
  /// showing album being renamed or deleted. Deferred because the controller
  /// also changes while go_router is building this page.
  void _scheduleAlbumUrlSync() {
    if (_albumUrlSyncScheduled) return;
    _albumUrlSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _albumUrlSyncScheduled = false;
      if (!mounted) return;
      final link = _controller.albumLink;
      // The same value is already the location, so writing it is skipped.
      if (link != widget.album) context.go(AppRoutes.photosAlbum(link));
    });
  }

  void _onCommentCountsChanged() =>
      _controller.commentSummaries = _comments.summaries;

  /// Opens the comments on the photo [id] of the shared [album], and counts
  /// again once they close.
  Future<void> _showComments(PhotoAlbum album, String id) async {
    final itemId = _controller.albumItemIdOf(id);
    final path = _controller.quarkPathOf(id);
    if (itemId == null || path == null) return;
    await showPhotoCommentsSheet(
      context,
      albumId: album.id,
      itemId: itemId,
      photoName: path.relPath.split('/').last,
    );
    unawaited(_comments.refresh());
  }

  void _onControllerChanged() {
    _scheduleAlbumUrlSync();
    final c = _controller;
    // Only a shared album has anyone to talk to, so only one has counts.
    final showing = c.selectedAlbum;
    unawaited(
      _comments.showAlbum(
        !_demo &&
                showing != null &&
                (showing.isSharedWithMe || showing.isSharedByMe)
            ? showing.id
            : null,
      ),
    );
    final nextView = (
      c.selectedAlbumId,
      c.smartAlbum,
      c.mediaType,
      c.selectedCategory,
      c.sortField,
      c.sortOrder,
    );
    if (nextView != _viewKey) {
      _viewKey = nextView;
      _topPhoto.value = 0;
      _anchoredPhoto = null;
      _zoomGeneration++;
    }
    if (c.sparseLoadVersion != _seenSparseLoadVersion) {
      _seenSparseLoadVersion = c.sparseLoadVersion;
      final anchor = _anchoredPhoto;
      final filledOffset = c.lastSparseLoadOffset;
      if (anchor != null &&
          filledOffset != null &&
          filledOffset <= anchor &&
          c.zoomLevel == PhotoZoomLevel.days) {
        _scheduleAnchorRealign();
      }
    }
  }

  void _scheduleAnchorRealign() {
    if (_realignScheduled) return;
    _realignScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _realignScheduled = false;
      if (!mounted) return;
      final anchor = _anchoredPhoto;
      if (anchor == null || _controller.zoomLevel != PhotoZoomLevel.days) {
        return;
      }
      _topPhoto.value = anchor;
      _jumpGridTo(anchor);
    });
  }

  @override
  void dispose() {
    _eventSub?.cancel();
    _trashSub?.cancel();
    _peekTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _monthsScrollController.dispose();
    _yearsScrollController.dispose();
    _topPhoto.dispose();
    _libraryPane.dispose();
    _controller.removeListener(_onControllerChanged);
    _comments.removeListener(_onCommentCountsChanged);
    _comments.dispose();
    _controller.dispose();
    _deleted.dispose();
    _tags.dispose();
    _dates.dispose();
    _lookBack.dispose();
    super.dispose();
  }

  /// Rebuilds for a resized or hidden sidebar, which moves the grid's
  /// column count.
  void _onLibraryPaneChanged() => setState(() {});

  void _onScroll() {
    // Two Days views share the controller only for the moment one fades
    // into the other.
    if (_scrollController.positions.length != 1) return;

    final currentScroll = _scrollController.position.pixels;
    final maxScroll = _scrollController.position.maxScrollExtent;

    if (_isProgrammaticJump) {
      _lastScrollOffset = currentScroll;
      return;
    }

    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      _anchoredPhoto = null;
    }

    final fabVisible = QuarkCreateFab.visibleAfterScroll(
      offset: currentScroll,
      delta: currentScroll - _lastScrollOffset,
      visible: _fabVisible,
    );
    _lastScrollOffset = currentScroll;
    if (fabVisible != _fabVisible) setState(() => _fabVisible = fabVisible);

    // Trigger fetch when scrolled past 80%
    if (currentScroll >= maxScroll * 0.8) {
      _controller.loadMoreQuarkPhotos();
    }
    final top = _gridKey.currentState?.indexAtTop;
    if (top != null) _topPhoto.value = _controller.photoOfTile(top);
  }

  /// Zooms to [level] (#4173), and lands where the zoom was aimed: a year
  /// tapped opens Months at [year], a month tapped opens Days at [month],
  /// and zooming out from Days opens Months at the month on top.
  void _zoomTo(
    PhotoZoomLevel level, {
    int? year,
    PhotoTimelineMonth? month,
    int? startIndex,
  }) {
    final c = _controller;
    final from = c.zoomLevel;
    if (c.selectionMode || level == from) return;
    final onTop = from == PhotoZoomLevel.days
        ? c.monthOfPhoto(_topPhoto.value)
        : null;
    final onTopIndex = from == PhotoZoomLevel.days ? _topPhoto.value : null;
    _anchoredPhoto = null;
    final generation = ++_zoomGeneration;
    _gridKey = GlobalKey();
    _monthsKey = GlobalKey();
    c.setZoomLevel(level);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _zoomGeneration) return;
      if (c.zoomLevel != level) return;
      switch (level) {
        case PhotoZoomLevel.months:
          final target = year ?? onTop?.year;
          if (target != null) {
            _monthsKey.currentState?.jumpToMonth(
              year: target,
              month: year == null ? onTop?.month : null,
              startIndex: startIndex ?? onTopIndex,
            );
          }
        case PhotoZoomLevel.days:
          final first = month == null
              ? null
              : (month.startIndex ??
                    c.firstPhotoOf(year: month.year, month: month.month));
          if (first != null) _scrubTo(first);
        case PhotoZoomLevel.years:
          break;
      }
    });
  }

  /// Scrolls the Days grid to the photo at [index] of the timeline: the
  /// scrubber's thumb, or a month tapped in Months. The slots it lands on
  /// ask for their pages; nothing in between is loaded (#4494).
  void _scrubTo(int index) {
    _anchoredPhoto = index;
    _topPhoto.value = index;
    _jumpGridTo(index);
  }

  void _jumpGridTo(int photoIndex) {
    _isProgrammaticJump = true;
    try {
      _gridKey.currentState?.jumpToIndex(_controller.tileOfPhoto(photoIndex));
    } finally {
      _isProgrammaticJump = false;
    }
  }

  /// The viewer says when it changed something.
  @override
  bool get refreshesWhenUncovered => false;

  @override
  Future<void> refresh() async {
    final reloadTags = _tags.hasLoaded;
    // Not waited for: the search takes seconds, and the grid need not.
    if (!_demo) unawaited(CastController.instance.findTargets());
    await Future.wait([
      _controller.refresh(),
      if (!_demo) _deleted.refresh(),
      if (!_demo) _lookBack.load(),
      if (reloadTags) _tags.load(),
    ]);
    if (reloadTags && _tags.error == null) _syncFilterWithTags();
  }

  /// Lists the account's tags again after they changed (#3567), drops a
  /// removed tag from the filter, and reloads any tag-filtered grid or
  /// tag-rule collection whose photos or counts may have moved (#4541).
  Future<void> _tagsChanged() async {
    var relisted = false;
    if (_tags.hasLoaded) {
      await _tags.load();
      if (!mounted) return;
      if (_tags.error == null) relisted = _syncFilterWithTags();
    }
    if (!mounted || relisted) return;
    await _refreshForTagChange();
  }

  /// Reloads what a tag change can alter (#3567, #4541): the grid and album
  /// tree when narrowed by a tag or showing a tag-rule collection, else the
  /// album tree alone when any collection uses a tag rule so sidebar counts
  /// follow.
  Future<void> _refreshForTagChange() async {
    final showsTagRule =
        _controller.selectedAlbum?.rules?.tags.isNotEmpty ?? false;
    if (_controller.filter.tagIds.isNotEmpty || showsTagRule) {
      await manualRefresh();
    } else if (_controller.hasTagRuleCollection) {
      await _controller.loadAlbums();
    }
  }

  /// Drops from the filter any tag the account no longer has. Returns
  /// whether that changed the filter, which lists the grid again.
  bool _syncFilterWithTags() {
    if (!mounted) return false;
    final filter = _controller.filter;
    final kept = filter.keepingTags(_tags.tags.map((tag) => tag.id));
    if (kept == filter) return false;
    unawaited(_controller.setFilter(kept));
    return true;
  }

  /// Opens the filter: favorites and the account's tags (#3567).
  void _openFilter() => PhotoFilterSheet.show(
    context,
    photos: _controller,
    tags: _tags,
    onManageTags: _manageTags,
  );

  /// Opens the account's tag list, to rename or remove a tag.
  void _manageTags() => PhotoTagsManageSheet.show(
    context,
    controller: _tags,
    onChanged: _syncFilterWithTags,
  );

  /// Tags the selected photos (#3567). A grid filtered by tag or a tag-rule
  /// collection lists again once the editor closes, since the selection may
  /// now belong in it, and any other view reloads the album tree when a
  /// collection uses a tag rule so sidebar counts follow (#4541).
  Future<void> _tagSelection() async {
    final changed = await PhotoTagSheet.show(
      context,
      controller: _tags,
      photos: _controller.selectedQuarkPhotos,
    );
    if (changed && mounted) await _refreshForTagChange();
  }

  /// Opens the location editor on the selection's still photos (#4175). The
  /// Quark checks each one can be written to; a refusal shows in the dialog.
  /// Nothing the grid shows changes, so a change only ends the selection.
  Future<void> _locateSelection() async {
    final photos = _controller.selectedQuarkStills;
    if (photos.isEmpty) return;
    final changed = await showPhotoLocationDialog(context, photos: photos);
    if (!changed || !mounted) return;
    _controller.exitSelectionMode();
    showMessage(
      context,
      photos.length == 1
          ? 'Location updated'
          : 'Location updated for ${photos.length} photos',
    );
  }

  void _toggleSearch() {
    setState(() => _searchOpen = !_searchOpen);
    if (!_searchOpen) _controller.setSearchQuery('');
  }

  void _onPhotoTap(List<PhotoItem> photos, int index) {
    if (_controller.selectionMode) {
      _controller.toggleSelection(photos[index].id);
    } else {
      _openPhoto(index);
    }
  }

  Future<void> _toggleFavorite(String id) async {
    try {
      await _controller.toggleFavorite(id);
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'update the favorite'));
      }
    }
  }

  /// Opens the photo at [index] of the grid in the image viewer, or a video
  /// in the video player, streamed rather than downloaded (#3428).
  Future<void> _openPhoto(int index) async {
    if (_isOpeningPhoto) return;
    final video = _controller.videoAt(index);
    if (video != null) {
      await widget.playVideo(context, video.url, video.name);
      return;
    }
    _isOpeningPhoto = true;
    try {
      final album = _controller.selectedAlbum;
      final opened = await _controller.openPhotoAt(index);
      if (opened == null || !mounted) return;
      final (bytes, name, relPath, serial) = _forViewer(opened);
      final changed = await pushWithBrowserBack<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => ImageViewerPage(
            bytes: bytes!,
            name: name,
            initialIndex: index,
            imageCount: _controller.photoCount,
            // The whole library, not the pages loaded so far (#3357).
            totalCount: _controller.photoTotal,
            onLoadMore: _controller.loadMoreQuarkPhotos,
            relPath: relPath,
            serial: serial,
            getImageCount: () async => _controller.photoCount,
            onLoadImage: _loadPhotoAt,
            onPrefetchImage: _controller.prefetchPhotoAt,
            // Videos sit in the grid too, so a swipe reaches them (#3428).
            videoAt: _controller.videoAt,
            playVideo: widget.playVideo,
            onSlideshow: (index) => _playSlideshow(
              startIndex: _controller.slideshowIndexOfTile(index),
            ),
            // Only a user album offers "remove from this album" in the viewer;
            // the Quark fills system albums itself (#992).
            sourceAlbum: _demo || (album?.isSystemAlbum ?? true) ? null : album,
            sharedLibrary: _controller.sharedLibrary,
            moveToShared: _controller.moveToShared,
          ),
        ),
      );
      if (changed == true) await manualRefresh();
    } finally {
      _isOpeningPhoto = false;
    }
  }

  /// Opens the look-back's photo [photo] in the image viewer, which steps
  /// through the look-back's other photos (#3497).
  Future<void> _openLookBackPhoto(PhotoItem photo) async {
    if (_isOpeningPhoto) return;
    final index = _lookBack.indexOf(photo.id);
    if (index < 0) return;
    _isOpeningPhoto = true;
    try {
      final (bytes, name, relPath, serial) = await _lookBack.loadPhotoAt(index);
      if (bytes == null || !mounted) return;
      final changed = await pushWithBrowserBack<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => ImageViewerPage(
            bytes: bytes,
            name: name,
            initialIndex: index,
            imageCount: _lookBack.photos.length,
            relPath: relPath,
            serial: serial,
            onLoadImage: _lookBack.loadPhotoAt,
            sharedLibrary: _controller.sharedLibrary,
            moveToShared: _controller.moveToShared,
          ),
        ),
      );
      if (changed == true) await manualRefresh();
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'open the photo'));
    } finally {
      _isOpeningPhoto = false;
    }
  }

  /// Keeps [photo] out of the look-back from now on (#3497).
  Future<void> _dismissLookBackPhoto(PhotoItem photo) async {
    try {
      await _lookBack.dismiss(photo.id);
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'hide the photo'));
    }
  }

  /// Loads the photo at [index] for the open viewer.
  ///
  /// A 404 is the only answer that means the photo is really gone, and it is
  /// the only one worth a full grid refetch — the grid behind the viewer is
  /// stale. Every other failure propagates so the viewer can offer a retry,
  /// and leaves the grid alone rather than paying for a refetch on one flaky
  /// request (#1708).
  Future<LoadedPhoto> _loadPhotoAt(int index) async {
    try {
      return _forViewer(await _controller.loadPhotoAt(index));
    } on ApiException catch (e) {
      if (e.statusCode == 404) await manualRefresh();
      rethrow;
    }
  }

  /// A sample photo has no Quark path, so the viewer gets none and keeps its
  /// metadata, rotate, delete, and album actions off.
  LoadedPhoto _forViewer(LoadedPhoto photo) {
    final (bytes, name, _, _) = photo;
    return _demo ? (bytes, name, null, null) : photo;
  }

  /// Uploads after asking which device to write to (#3194).
  Future<void> _uploadToDevice() => _uploadPhotos(chooseDevice: true);

  Future<void> _uploadPhotos({bool chooseDevice = false}) async {
    if (_controller.isUploading) return;
    try {
      final picked = await FilePicker.pickFiles(type: FileType.media);
      if (picked.isEmpty || !mounted) return;

      // A user album showing takes the upload too (#2240). System albums,
      // collections and Favorites are filled by the Quark or by starring, so
      // those stay a plain library upload.
      final showing = _controller.selectedAlbum;
      final album = showing == null || !showing.canAddPhotos ? null : showing;

      try {
        final serial = await _uploadSerial(chooseDevice: chooseDevice);
        if (serial == null) return;
        final outcome = await _controller.uploadPhotos(
          picked,
          serial: serial.isNotEmpty ? serial : null,
          albumId: album?.id,
        );
        if (!mounted) return;
        final uploaded =
            'Uploaded ${picked.length == 1 ? picked.first.name : '${picked.length} photos'}';
        if (outcome == null || album == null) {
          showMessage(context, uploaded);
        } else if (outcome.failed == 0) {
          showMessage(context, '$uploaded to "${album.name}"');
        } else {
          final which = outcome.failed < picked.length
              ? '${outcome.failed} of them'
              : picked.length == 1
              ? 'it'
              : 'them';
          showMessage(
            context,
            '$uploaded. '
            '${Errors.message(outcome.error, 'add $which to "${album.name}"')}',
          );
        }
        await manualRefresh();
      } catch (e) {
        if (mounted) {
          showMessage(context, Errors.message(e, 'upload your photos'));
        }
      }
    } on MissingPluginException {
      if (mounted) {
        showMessage(
          context,
          'File picker not available. Fully restart the app.',
        );
      }
    }
  }

  /// Uploads the photos among files dragged onto the page, the same way the
  /// upload button does, and says so when something dropped is not a photo
  /// rather than dropping it silently (#2214).
  Future<void> _uploadDroppedFiles(List<DropItem> items) async {
    if (_controller.isUploading) return;
    final (:photos, :notPhotos) = _controller.sortDroppedFiles(items);
    if (photos.isEmpty) {
      if (notPhotos > 0) showMessage(context, Errors.notPhotos(notPhotos));
      return;
    }

    try {
      final serial = await _uploadSerial();
      if (serial == null || !mounted) return;
      final uploaded = await _controller.uploadDroppedPhotos(
        photos,
        serial: serial.isNotEmpty ? serial : null,
      );
      if (!mounted) return;
      final skipped = notPhotos > 0 ? ' ${Errors.notPhotos(notPhotos)}' : '';
      showMessage(
        context,
        'Uploaded ${uploaded == 1 ? '1 photo' : '$uploaded photos'}.$skipped',
      );
      await manualRefresh();
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'upload your photos'));
      }
    }
  }

  /// The serial of the device an upload goes to — `''` for built-in
  /// storage — or null when the user dismissed the device picker.
  /// [chooseDevice] asks even when there is a default (#3194). Throws when
  /// the devices cannot be listed (#3192). [forUpload] false picks a drive
  /// to read from rather than write to (#5140).
  Future<String?> _uploadSerial({
    bool chooseDevice = false,
    bool forUpload = true,
  }) => _controller.uploadSerial(
    chooseDevice: chooseDevice,
    forUpload: forUpload,
    pick: (targets, initial, notice) async => mounted
        ? showDeviceUploadPicker(
            context,
            targets,
            initial: initial,
            notice: notice,
          )
        : null,
  );

  Future<void> _pickAlbumForSelection() async {
    final album = await AlbumPickerSheetHost.show(
      context,
      selectedCount: _controller.selectedIds.length,
      loadAlbums: _controller.fetchAlbums,
      // A household with no albums yet is exactly the one adding photos to
      // its first (#2041), so the sheet can make it rather than sending them
      // away to do it.
      onCreateAlbum: _createAlbumForSelection,
    );
    if (album == null || !mounted) return;
    await _addSelectedTo(album);
  }

  /// Names and creates an album from inside the picker, for a Quark with none
  /// yet. Answers with it so the picker can hand it straight back (#2041).
  Future<AlbumItem?> _createAlbumForSelection() async {
    final name = await AlbumNameDialog.show(
      context,
      title: 'New album',
      isNameTaken: (name) => _controller.albumNameTaken(name),
    );
    if (name == null || name.isEmpty) return null;
    try {
      return await _controller.createAlbum(name);
    } catch (e) {
      if (mounted) showMessage(context, Errors.album(e, 'create the album'));
      return null;
    }
  }

  Future<void> _addSelectedTo(AlbumItem album) async =>
      _reportAdded(album.name, await _controller.addSelectedToAlbum(album.id));

  void _beginCarry(List<String> ids) {
    if (!mounted) return;
    _peekTimer?.cancel();
    _libraryPeeks = true;
    _controller.beginCarry();
  }

  void _endCarry() {
    if (!mounted) return;
    _controller.endCarry();
    _lingerPeek();
  }

  void _lingerPeek() {
    _peekTimer?.cancel();
    _peekTimer = Timer(PhotoGridConfig.libraryPeekLinger, () {
      if (mounted) setState(() => _libraryPeeks = false);
    });
  }

  /// Makes an album of the photos dropped on New album, which the library
  /// then holds open for its name.
  Future<void> _dropOnNewAlbum(PhotoCarry photos) async {
    try {
      final (:album, :outcome) = await _controller.addCarriedToNewAlbum(
        photos.ids,
      );
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
      _reportAdded(
        album.name,
        outcome,
        undo: () => _undoDrop(album.id, outcome.addedPhotos, isNew: true),
      );
    } catch (e) {
      if (mounted) showMessage(context, Errors.album(e, 'create the album'));
    }
  }

  Future<void> _nameNewAlbum(String name) async {
    _lingerPeek();
    try {
      await _controller.nameNewAlbum(name);
    } catch (e) {
      if (mounted) showMessage(context, Errors.album(e, 'rename the album'));
    }
  }

  /// Puts the photos carried out of the grid into the album they were dropped
  /// on (#5876), and offers to take them back out.
  Future<void> _dropOnAlbum(AlbumItem album, PhotoCarry photos) async {
    final outcome = await _controller.addCarriedToAlbum(album.id, photos.ids);
    if (!mounted) return;
    // The drop is what the user is looking at, so it goes ahead of whatever
    // an earlier one said.
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    _reportAdded(
      album.name,
      outcome,
      undo: () => _undoDrop(album.id, outcome.addedPhotos),
    );
  }

  Future<void> _undoDrop(
    int albumId,
    List<({String serial, String relPath})> photos, {
    bool isNew = false,
  }) async {
    try {
      await (isNew
          ? _controller.undoNewAlbum(albumId, photos)
          : _controller.undoAddToAlbum(albumId, photos));
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'undo that'));
    }
  }

  /// Says how adding photos to the album called [name] went, with Undo when
  /// [undo] is given and there is something to take back.
  void _reportAdded(
    String name,
    AddToAlbumOutcome outcome, {
    VoidCallback? undo,
  }) {
    if (!mounted) return;

    final added = outcome.added;
    if (added == 0 && outcome.skipped > 0) {
      showMessage(
        context,
        'No photos added — device photos cannot be added to albums yet',
      );
    } else if (added == 0 && outcome.alreadyIn > 0 && outcome.failed == 0) {
      // Nothing changed, so nothing was added (#3361).
      showMessage(
        context,
        outcome.alreadyIn == 1
            ? 'Already in "$name"'
            : '${outcome.alreadyIn} photos already in "$name"',
      );
    } else if (added > 0) {
      final notes = [
        if (outcome.alreadyIn > 0) '${outcome.alreadyIn} already in it',
        if (outcome.failed > 0) '${outcome.failed} failed',
      ];
      showMessage(
        context,
        '$added ${added == 1 ? 'photo' : 'photos'} added to "$name"'
        '${notes.isEmpty ? '' : ' (${notes.join(', ')})'}',
        action: undo == null
            ? null
            : SnackBarAction(
                key: const ValueKey('photo_drop_undo'),
                label: 'Undo',
                onPressed: undo,
              ),
      );
    } else {
      showMessage(
        context,
        Errors.message(outcome.error, 'add photos to "$name"'),
      );
    }
  }

  /// Says how an action on the selection went when any of it failed; the
  /// photos that failed stay selected for another try (#4154).
  void _reportSelection(
    SelectionOutcome outcome,
    String Function(String photos) action,
  ) {
    if (!mounted || outcome.failed == 0) return;
    showMessage(
      context,
      Errors.selection(
        outcome.error,
        action,
        failed: outcome.failed,
        total: outcome.total,
      ),
    );
  }

  /// Favorites the selection, or takes it out of Favorites when every photo already is
  /// one; [favorite] false always takes it out, for Remove from favorites.
  Future<void> _favoriteSelection({bool? favorite}) async {
    final want = favorite ?? !_controller.selectionAllFavorites;
    final outcome = await _controller.favoriteSelected(favorite: want);
    _reportSelection(
      outcome,
      (photos) => want ? 'favorite $photos' : 'unfavorite $photos',
    );
  }

  Future<void> _downloadSelection() async => _reportSelection(
    await _controller.downloadSelected(),
    (photos) => 'download $photos',
  );

  /// Puts the selected Quark photos into the phone's photo library
  /// (#4167), then leaves selection.
  Future<void> _saveSelectionToPhone() async {
    final items = _controller.selectedSaveToPhoneItems();
    await SaveToPhoneDialog.show(
      context,
      title: 'Save to phone',
      items: () async => items,
    );
    if (mounted) _controller.exitSelectionMode();
  }

  /// Puts every photo in [album] into the phone's photo library (#4167).
  Future<void> _restoreAlbumToPhone(AlbumItem album) => SaveToPhoneDialog.show(
    context,
    title: 'Restore to this phone',
    items: () => SaveToPhoneController.albumItems(album.id),
  );

  /// Exports the selection as new files of a chosen size, format and
  /// metadata (#4209): one photo at once, several as one job.
  Future<void> _exportSelection() async {
    final photos = _controller.selectedQuarkPhotos;
    if (photos.isEmpty) return;
    if (await exportPhotosWithSheet(context, photos) && mounted) {
      _controller.exitSelectionMode();
    }
  }

  Future<void> _copySelection() async {
    final outcome = await _controller.copySelected();
    if (!mounted) return;
    if (outcome.failed == 0 && outcome.done > 0) {
      showMessage(
        context,
        outcome.done == 1 ? 'Made 1 copy' : 'Made ${outcome.done} copies',
      );
    }
    _reportSelection(outcome, (photos) => 'copy $photos');
  }

  /// Opens the collage editor on the selection, and when it saves, leaves
  /// selection and says where the collage went (#4190).
  Future<void> _makeCollage() => _afterMontage(
    CollageEditorPage.open(context, photos: _controller.selectedMontagePhotos),
  );

  /// Opens the animated GIF editor on the selection, as [_makeCollage].
  Future<void> _makeAnimation() => _afterMontage(
    AnimationEditorPage.open(
      context,
      photos: _controller.selectedMontagePhotos,
    ),
  );

  Future<void> _afterMontage(Future<MontageResult?> editing) async {
    final result = await editing;
    if (result == null || !mounted) return;
    _controller.exitSelectionMode();
    showMessage(
      context,
      [
        'Saved ${result.name}.',
        if (result.skipped.isNotEmpty) Errors.montageLeftOut(result.skipped),
      ].join(' '),
    );
  }

  Future<void> _applyPresetToSelection() async {
    if (_controller.selectedPhotoCount == 0) return;
    final List<PhotoPreset> presets;
    try {
      presets = await _controller.loadPresets();
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'load your presets'));
      return;
    }
    if (!mounted) return;
    final photoCount = _controller.selectedPhotoCount;
    if (photoCount == 0) return;
    final choice = await pickPresetToApply(
      context,
      photoCount: photoCount,
      presets: presets,
    );
    if (choice == null || !mounted) return;
    final outcome = await _controller.applyPresetToSelected(
      choice.preset,
      asCopies: choice.asCopies,
    );
    if (!mounted) return;
    if (outcome.failed == 0 && outcome.done > 0) {
      final photos = outcome.done == 1 ? '1 photo' : '${outcome.done} photos';
      showMessage(
        context,
        'Applying "${choice.preset.name}" to $photos. Follow it in Jobs.',
      );
    }
    _reportSelection(outcome, (photos) => 'apply the preset to $photos');
  }

  /// Pastes the edits Copy edits copied in the editor onto the selection's
  /// photos, as one job (#4197).
  Future<void> _pasteEditsToSelection() async {
    final copied = PhotoEditClipboard.instance.value;
    final photoCount = _controller.selectedPhotoCount;
    if (copied == null || photoCount == 0) return;
    final asCopies = await confirmPasteEdits(context, photoCount: photoCount);
    if (asCopies == null || !mounted) return;
    final outcome = await _controller.pasteEditsToSelected(
      copied,
      asCopies: asCopies,
    );
    if (!mounted) return;
    if (outcome.failed == 0 && outcome.done > 0) {
      final photos = outcome.done == 1 ? '1 photo' : '${outcome.done} photos';
      showMessage(context, 'Pasting edits onto $photos. Follow it in Jobs.');
    }
    _reportSelection(outcome, (photos) => 'paste the edits onto $photos');
  }

  Future<void> _deleteSelection() async {
    final count = _controller.selectedIds.length;
    final one = count == 1;
    final confirmed = await confirmAction(
      context,
      title: one
          ? 'Move 1 photo to the trash?'
          : 'Move $count photos to the trash?',
      message:
          'You can restore ${one ? 'it' : 'them'} from the trash for '
          '${TrashConfig.retentionDays} days.',
      confirmLabel: 'Move to Trash',
      keyPrefix: 'photo_selection_delete',
      destructive: true,
    );
    if (confirmed != true || !mounted) return;
    final outcome = await _controller.deleteSelected();
    if (!mounted) return;
    _reportSelection(outcome, (photos) => 'move $photos to the trash');
    if (!_demo && outcome.done > 0) await _deleted.refresh();
  }

  /// Opens Adjust date on the selection (#4174): shift its dates, say which
  /// time zone it was taken in, or give it one date. The Quark applies it in
  /// one request and its `photos_changed` event reloads the grid; the
  /// snack bar offers Undo.
  Future<void> _adjustSelectionDates() async {
    final photos = _controller.selectedQuarkPhotos;
    if (photos.isEmpty) return;
    final action = await AdjustPhotoDatesDialog.show(
      context,
      count: photos.length,
    );
    if (action == null || !mounted) return;
    final result = await _dates.apply(photos, action);
    if (!mounted) return;
    if (result == null) {
      showMessage(context, Errors.message(_dates.error, 'change the dates'));
      return;
    }
    _controller.exitSelectionMode();
    showMessage(
      context,
      PhotoDateCopy.done(result),
      action: result.changed == 0
          ? null
          : SnackBarAction(
              key: const ValueKey('photo_dates_undo'),
              label: 'Undo',
              onPressed: _undoSelectionDates,
            ),
    );
  }

  /// Puts back the dates the last Adjust date replaced.
  Future<void> _undoSelectionDates() async {
    if (await _dates.undo() == null && mounted) {
      showMessage(context, Errors.message(_dates.error, 'undo the change'));
    }
  }

  /// Archives the selection, or moves it into the private collection,
  /// after the rules are shown and confirmed (#4487).
  Future<void> _markSelection(PhotoMark mark) async {
    final count = _controller.selectedIds.length;
    if (!await confirmPhotoMark(context, mark, count: count) || !mounted) {
      return;
    }
    final outcome = await _controller.markSelected(mark);
    if (!mounted || outcome.total == 0) return;
    showMessage(
      context,
      outcome.failed == 0
          ? PhotoMarkCopy.done(mark, marked: true, count: outcome.done)
          : Errors.photoMarkSelection(
              outcome.error,
              (photos) => PhotoMarkCopy.addAction(mark, photos),
              failed: outcome.failed,
              total: outcome.total,
            ),
    );
  }

  /// Moves the selection into the shared library when [add], or back out
  /// (#4181), and says how many went and why any did not.
  Future<void> _moveSelectionToShared({required bool add}) async {
    final outcome = await _controller.moveSelectedToShared(add: add);
    if (!mounted || outcome.total == 0) return;
    showMessage(
      context,
      outcome.failed == 0
          ? SharedLibraryCopy.done(add: add, count: outcome.done)
          : Errors.selection(
              outcome.error,
              (photos) => SharedLibraryCopy.action(photos, add: add),
              failed: outcome.failed,
              total: outcome.total,
            ),
    );
  }

  /// The same for the one photo at [path], from its menu.
  Future<void> _movePhotoToShared(
    ({String serial, String relPath}) path, {
    required bool add,
  }) async {
    try {
      await _controller.moveToShared(path, add: add);
      if (mounted) showMessage(context, SharedLibraryCopy.done(add: add));
    } catch (e) {
      if (!mounted) return;
      showMessage(
        context,
        Errors.message(e, SharedLibraryCopy.action('the photo', add: add)),
      );
    }
  }

  Future<void> _removeSelectionFromAlbum() async {
    final count = _controller.selectedIds.length;
    final one = count == 1;
    final confirmed = await confirmAction(
      context,
      title: one
          ? 'Remove 1 photo from the album?'
          : 'Remove $count photos from the album?',
      message:
          'This removes ${one ? 'the photo' : 'them'} from this album. The '
          'files on disk are not affected.',
      confirmLabel: 'Remove',
      keyPrefix: 'photo_selection_remove',
      destructive: true,
    );
    if (confirmed != true || !mounted) return;
    _reportSelection(
      await _controller.removeSelectedFromAlbum(),
      (photos) => 'remove $photos from the album',
    );
  }

  /// The share sheet for the one photo selected, or several sent at once to
  /// another app (#5898).
  void _shareSelection() {
    final paths = [
      for (final id in _controller.selectedIds) ?_controller.quarkPathOf(id),
    ];
    if (paths.isEmpty) return;
    if (paths.length > 1) {
      showSendSheet(
        context,
        title: 'Send ${paths.length} photos',
        files: [
          for (final path in paths)
            (deviceSerial: path.serial, relPath: path.relPath, isFolder: false),
        ],
      );
      return;
    }
    final path = paths.single;
    showShareSheet(
      context,
      deviceSerial: path.serial,
      relPath: path.relPath,
      name: path.relPath.split('/').last,
    );
  }

  /// Shows the album [id] in place, or All photos for null, at its canonical
  /// link. [didUpdateWidget] hands the new URL to the controller.
  void _showAlbum(int? id) {
    _controller.showMediaType(null);
    // All photos is already the URL a smart album shows at.
    if (id == null) _controller.showSmartAlbum(null);
    context.go(
      AppRoutes.photosAlbum(id == null ? null : _controller.albumLinkFor(id)),
    );
  }

  /// Shows a smart album in place of the grid (#4180), from its top. The URL
  /// moves to the library once the controller has it.
  void _showSmartAlbum(SmartAlbum smart) {
    _controller.showMediaType(null);
    if (smart == SmartAlbum.recentlyDeleted && _searchOpen) {
      setState(() => _searchOpen = false);
      _controller.setSearchQuery('');
    }
    _controller.showSmartAlbum(smart);
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  /// Shows a media type view (#4178) in place of the library or an album,
  /// from its top. Like a smart album it is not in the URL: the URL moves to
  /// the library, and that leaves the view showing.
  void _showMediaType(PhotoMediaType type) {
    if (_controller.selectedAlbumId != null) {
      context.go(AppRoutes.photosAlbum(null));
    }
    _controller.showMediaType(type);
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  /// Puts a photo from Recently deleted back where it was deleted from. The
  /// Quark announces it like an upload, so the library reloads on its own.
  Future<void> _restoreDeleted(String id) async {
    try {
      await _deleted.restore(id);
      if (mounted) showMessage(context, 'Photo restored');
    } catch (e) {
      if (mounted) showMessage(context, Errors.restore(e, 'restore the photo'));
    }
  }

  /// Deletes a photo from Recently deleted for good, once the user agrees.
  Future<void> _deleteForever(String id) async {
    final confirmed = await confirmAction(
      context,
      title: 'Delete this photo forever?',
      message: 'It will be gone for good and cannot be restored.',
      confirmLabel: 'Delete forever',
      keyPrefix: 'recently_deleted_delete',
      destructive: true,
    );
    if (confirmed != true || !mounted) return;
    try {
      await _deleted.deleteForever(id);
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'delete the photo'));
      }
    }
  }

  /// The library picker a phone shows in place of the sidebar (#4149). A
  /// pick starts the grid from its top, since the grid now shows another
  /// album or category.
  void _openLibraryPicker() {
    PhotoLibrarySheet.show(
      context,
      controller: _controller,
      onShowAlbum: (id) {
        _showAlbum(id);
        if (_scrollController.hasClients) _scrollController.jumpTo(0);
      },
      onCreateAlbum: _createAlbum,
      onCreateCollection: _demo ? null : _createCollection,
      onAlbumMenu: _showAlbumActions,
      onShowSmartAlbum: _showSmartAlbum,
      onShowMediaType: _showMediaType,
      showsRecentlyDeleted: !_demo,
      recentlyDeletedCount: _deleted.count,
      onOpenCollection: _demo ? null : _openCollection,
      onOpenLocations: _openLocations,
      onOpenTrips: _openTrips,
    );
  }

  /// Opens the Locations view (#3557), or null while it is not offered: in
  /// Demo mode, and while the photo map is off for this account (#4277).
  VoidCallback? get _openLocations =>
      _demo || !AppSettings.instance.photoMapEnabled.value
      ? null
      : () => context.go(AppRoutes.photoLocations);

  /// Opens the trips (#4187), offered when Locations is: trips are worked
  /// out from where the photos were taken.
  VoidCallback? get _openTrips =>
      _openLocations == null ? null : () => context.go(AppRoutes.photoTrips);

  /// Opens the archive or the private collection (#4487), drill-downs of
  /// their own.
  void _openCollection(PhotoMark collection) => context.go(
    collection == PhotoMark.archived
        ? AppRoutes.photoArchive
        : AppRoutes.photoPrivate,
  );

  /// The grid-size slider a phone shows in a sheet from the Tools menu,
  /// rather than above the grid (#4149).
  void _openGridSize() {
    showQuarkSheet<void>(
      context,
      title: 'Grid size',
      builder: (sheetContext) => ListenableBuilder(
        listenable: _controller,
        builder: (sheetContext, _) {
          final bounds = PhotoGridConfig.columnBounds(
            QuarkSplitView.contentWidthOf(sheetContext),
          );
          return PhotoColumnsSlider(
            columns: _controller.columns,
            minColumns: bounds.min,
            maxColumns: bounds.max,
            onColumnsChanged: _controller.setColumns,
          );
        },
      ),
    );
  }

  /// Switches to All photos to pick photos for [album], and back to the album
  /// once they are added or the selection is canceled.
  void _addPhotosTo(AlbumItem album) {
    _controller.enterSelectionMode(addingTo: album);
    _showAlbum(null);
  }

  /// A photo's menu while an album shows, opened at [position] by the tile's
  /// button, a right-click or a long press. Selection stays a library
  /// feature. Demo albums refuse edits, so they get no menu, as before.
  void _showAlbumItemActions(PhotoAlbum album, String id, Offset position) {
    final path = _controller.quarkPathOf(id);
    if (_demo || path == null) return;
    AlbumItemMenu(
      onAddToAnotherAlbum: () => _showAddToAlbumSheet(path),
      onComments: album.isSharedWithMe || album.isSharedByMe
          ? () => _showComments(album, id)
          : null,
      onMakeCover: album.isArrangeable ? () => _makeCover(id) : null,
      onRemoveFromFavorites: album.isFavorites
          ? () => _toggleFavorite(id)
          : null,
      onRemoveFromAlbum: album.canAddPhotos || album.isCollection
          ? () => _removeFromAlbum(id)
          : null,
    ).showAt(context, position);
  }

  /// A Quark photo's menu in the library, opened at [position] by the tile's
  /// button or a right-click (#2276).
  void _showLibraryPhotoActions(PhotoItem photo, Offset position) {
    final path = _controller.quarkPathOf(photo.id);
    if (path == null) return;
    // A HEIC downloads in the format chosen in Settings, and the menu offers
    // the other one beside it (#4188).
    // A photo whose Download can lose its location also offers the other
    // choice for this one download (#4496).
    void original({DownloadStrip? strip}) =>
        _downloadPhoto(photo.id, strip: strip);
    void jpeg({DownloadStrip? strip}) => downloadViewedPhotoAsJpeg(
      context,
      path: path.relPath,
      serial: path.serial.isEmpty ? null : path.serial,
      name: photo.name,
      strip: strip,
    );
    final asJpeg = downloadsAsJpeg(photo.name);
    final locationDownload = flippedLocationDownload(photo.name);
    final stack = _controller.stackOf(photo.id);
    final inShared = _controller.isInSharedLibrary(photo.id);
    LibraryPhotoMenu(
      // A stack's tile acts on the photo it shows, and says so; its own
      // entries reach the rest (#4184).
      stackCount: stack?.count ?? 0,
      stackExpanded: stack?.expanded ?? false,
      onToggleStack: () => _controller.toggleStack(photo.id),
      onChoosePick: stack == null || stack.isPick || !stack.expanded
          ? null
          : () => _controller.choosePick(photo.id),
      onSelectAllInStack: () => _controller.selectAllInStack(photo.id),
      onUnstack: () => _controller.unstack(photo.id),
      onReviewDuplicates: _demo
          ? null
          : () => context.go(AppRoutes.photoDuplicates),
      isFavorite: photo.isFavorite,
      onAddToAlbum: () => _showAddToAlbumSheet(path),
      onToggleFavorite: () => _toggleFavorite(photo.id),
      onDownload: asJpeg ? jpeg : original,
      onShare: () => showShareSheet(
        context,
        deviceSerial: path.serial,
        relPath: path.relPath,
        name: photo.name,
      ),
      // A video is no picture for the clipboard, and duplicating is a
      // photo's (#3428).
      onCopy: photo.isVideo ? null : () => _copyToClipboard(photo.id),
      copyUnavailableReason: imageClipboardUnavailableReason,
      onDuplicate: photo.isVideo ? null : () => _duplicatePhoto(photo.id),
      inSharedLibrary: inShared,
      onToggleSharedLibrary: _controller.sharedLibrary.enabled
          ? () => _movePhotoToShared(path, add: !inShared)
          : null,
      onDelete: () => _deletePhoto(photo),
      otherFormatDownload: offersJpegDownload(photo.name)
          ? (
              label: otherFormatDownloadLabel(photo.name),
              onSelected: asJpeg ? original : jpeg,
            )
          : null,
      locationDownload: locationDownload == null
          ? null
          : (
              label: locationDownload.label,
              onSelected: () => asJpeg
                  ? jpeg(strip: locationDownload.strip)
                  : original(strip: locationDownload.strip),
            ),
    ).showAt(context, position);
  }

  /// The add-to-album sheet for the photo at [path], then the tree and the
  /// showing album reloaded when the sheet changed any album, so the
  /// sidebar's counts follow without a reload (#3361).
  Future<void> _showAddToAlbumSheet(
    ({String serial, String relPath}) path,
  ) async {
    final changed = await AddToAlbumSheetHost.show(
      context,
      deviceSerial: path.serial,
      relPath: path.relPath,
    );
    if (changed && mounted) await _controller.albumsChanged();
  }

  /// Downloads the Quark photo [id], losing what [strip] names (by default
  /// what Settings removes), and says so when its location stayed (#4496).
  Future<void> _downloadPhoto(String id, {DownloadStrip? strip}) async {
    try {
      final saved = await _controller.downloadPhoto(id, strip: strip);
      if (mounted && saved != null && saved.locationKept) {
        showMessage(context, Errors.locationNotRemoved(saved.name));
      }
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'download the photo'));
      }
    }
  }

  /// Copies the Quark photo [id] to the system clipboard (#3436).
  Future<void> _copyToClipboard(String id) =>
      copyPhotoToClipboard(context, () => _controller.photoBytes(id));

  /// Ctrl/Cmd+C in the library: copies the one selected photo (#3436).
  void _copySelectedToClipboard() {
    final selected = _controller.selectedIds;
    if (selected.length != 1) return;
    final id = selected.single;
    if (_controller.quarkPathOf(id) == null) return;
    _copyToClipboard(id);
  }

  Future<void> _duplicatePhoto(String id) async {
    try {
      final name = await _controller.copyPhoto(id);
      if (mounted && name != null) showMessage(context, 'Copy saved as $name');
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'copy the photo'));
    }
  }

  Future<void> _deletePhoto(PhotoItem photo) async {
    // The same confirmation Files and the image viewer use.
    final confirmed = await confirmDelete(context, '"${photo.name}"');
    if (confirmed != true || !mounted) return;
    try {
      await _controller.deletePhoto(photo.id);
      if (!_demo) await _deleted.refresh();
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'delete the photo'));
    }
  }

  Future<void> _removeFromAlbum(String id) async {
    if (!await RemoveFromAlbumDialog.show(context)) return;
    try {
      await _controller.removeFromSelectedAlbum(id);
    } catch (e) {
      if (mounted) {
        showMessage(
          context,
          Errors.message(e, 'remove the photo from the album'),
        );
      }
    }
  }

  /// Makes the photo [id] the showing album's cover (#4194).
  Future<void> _makeCover(String id) async {
    try {
      await _controller.makeCover(id);
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'change the cover'));
    }
  }

  /// Moves the photo [id] to where [targetId] is in the showing album's
  /// custom order (#4194). A save that fails puts the photo back and says so.
  Future<void> _movePhoto(String id, String targetId) async {
    try {
      await _controller.movePhoto(id, targetId);
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'save the order'));
    }
  }

  Future<void> _createAlbum({int? parentId}) async {
    final name = await AlbumNameDialog.show(
      context,
      title: 'New album',
      isNameTaken: (name) =>
          _controller.albumNameTaken(name, parentId: parentId),
    );
    if (name == null || name.isEmpty) return;
    try {
      await _controller.createAlbum(name, parentId: parentId);
    } catch (e) {
      if (mounted) showMessage(context, Errors.album(e, 'create the album'));
    }
  }

  /// Makes a rule-based collection (#3570), from a preset or from rules,
  /// and shows it.
  Future<void> _createCollection() async {
    final tags = await _collectionTags();
    if (!mounted) return;
    final result = await CollectionDialog.show(
      context,
      pickFolder: _pickCollectionFolder,
      isNameTaken: (name) => _controller.albumNameTaken(name),
      tags: tags,
    );
    if (result == null || !mounted) return;
    try {
      final id = await _controller.createCollection(
        preset: result.preset,
        name: result.name,
        rules: result.preset == null ? result.rules : null,
      );
      if (mounted) _showAlbum(id);
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.collection(e, 'create the collection'));
      }
    }
  }

  /// The account's tags for a collection's tag rule (#4541), listed first
  /// when nothing has listed them yet. A failed load offers none, and the
  /// rules keep the tags they already name.
  Future<List<PhotoTagItem>> _collectionTags() async {
    if (!_tags.hasLoaded) await _tags.load();
    return _tags.tagItems;
  }

  /// Edits the rules of the collection [album], and lists the photos taken
  /// out of it to put back.
  Future<void> _editCollection(AlbumItem album) async {
    final rules = _controller.albumById(album.id)?.rules;
    if (rules == null) return;
    final tags = await _collectionTags();
    if (!mounted) return;
    final initial = _tags.hasLoaded
        ? rules.keepingTags(_tags.tags.map((tag) => tag.id))
        : rules;
    final result = await CollectionDialog.show(
      context,
      initial: initial,
      tags: tags,
      pickFolder: _pickCollectionFolder,
      loadExclusions: () => _controller.collectionExclusions(album.id),
      onRestore: (photo) =>
          _controller.restoreCollectionExclusion(album.id, photo),
    );
    if (result == null || !mounted) return;
    try {
      await _controller.setCollectionRules(album.id, result.rules);
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.collection(e, 'save the rules'));
      }
    }
  }

  /// Sets, pauses or removes the rule the album [album] fills itself by
  /// (#3568), showing what the rule added and what was taken out. The
  /// account's tags are listed first, so the rule can name them (#4568).
  Future<void> _editAutoAdd(AlbumItem album) async {
    final current = _controller.albumById(album.id);
    if (current == null) return;
    if (!_tags.hasLoaded) await _tags.load();
    if (!mounted) return;
    final hasRule = current.autoAdd != null;
    final result = await AutoAddDialog.show(
      context,
      initial: current.autoAdd,
      initialPaused: current.autoAddPaused,
      pickFolder: _pickCollectionFolder,
      tags: [for (final tag in _tags.tags) tag.name],
      tagsError: _tags.error == null || _tags.hasLoaded
          ? null
          : Errors.photoTag(_tags.error, 'load your tags'),
      loadLog: hasRule ? () => _controller.autoAddLog(album.id) : null,
      loadExclusions: hasRule
          ? () => _controller.collectionExclusions(album.id)
          : null,
      onRestore: (photo) =>
          _controller.restoreCollectionExclusion(album.id, photo),
    );
    if (result == null || !mounted) return;
    try {
      if (result.rule case final rule?) {
        await _controller.setAutoAdd(album.id, rule, paused: result.paused);
      } else {
        await _controller.removeAutoAdd(album.id);
      }
    } catch (e) {
      if (mounted) showMessage(context, Errors.autoAdd(e, 'save the rule'));
    }
  }

  /// Pins the photos the collection [album] holds now as a normal album,
  /// after asking.
  /// Chooses how long photos stay in To-Do (#978), and saves it as the
  /// collection's arrival rule.
  Future<void> _editReviewWindow(AlbumItem album) async {
    final rules = _controller.albumById(album.id)?.rules;
    if (rules == null) return;
    final days = await ReviewWindowDialog.show(
      context,
      days: rules.reviewDays ?? 0,
    );
    if (days == null || !mounted) return;
    try {
      await _controller.setCollectionRules(
        album.id,
        rules.toValue().withReviewDays(days).toRules(),
      );
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.collection(e, 'save how long photos stay'));
      }
    }
  }

  Future<void> _convertCollection(AlbumItem album) async {
    if (!await ConvertCollectionDialog.show(context, name: album.name) ||
        !mounted) {
      return;
    }
    try {
      await _controller.convertCollection(album.id);
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.album(e, 'convert the collection'));
      }
    }
  }

  /// Asks for a drive, then a folder on it, for a collection's folder rule.
  Future<CollectionFolder?> _pickCollectionFolder() async {
    final String? serial;
    try {
      serial = await _uploadSerial(chooseDevice: true, forUpload: false);
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'list your drives'));
      return null;
    }
    if (serial == null || !mounted) return null;
    final rule = PhotoFolderRule(serial: serial, path: '').toCollectionFolder();
    final settings = AppSettings.instance;
    final folder = await ExportFolderDialog.show(
      context,
      driveName: rule.driveName,
      rootPath: serial.isEmpty
          ? landingPath(
              isAdmin: settings.isAdmin.value,
              username: settings.username,
            )
          : '',
      listFiles: (path) =>
          const FileBrowserController().fetchDeviceFiles(path, serial!),
      selectLabel: 'Choose this folder',
    );
    if (folder == null) return null;
    return PhotoFolderRule(
      serial: serial,
      path: folder.split('/').where((part) => part.isNotEmpty).join('/'),
    ).toCollectionFolder();
  }

  Future<void> _renameAlbum(AlbumItem album) async {
    final name = await AlbumNameDialog.show(
      context,
      title: 'Rename album',
      initial: album.name,
      isNameTaken: (name) => _controller.albumNameTaken(
        name,
        parentId: album.parentId,
        except: album.id,
      ),
    );
    if (name == null || name.isEmpty || name == album.name) return;
    try {
      await _controller.renameAlbum(album.id, name);
    } catch (e) {
      if (mounted) showMessage(context, Errors.album(e, 'rename the album'));
    }
  }

  Future<void> _deleteAlbum(AlbumItem album) async {
    if (!await DeleteAlbumDialog.show(context, albumName: album.name)) return;
    try {
      await _controller.deleteAlbum(album.id);
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'delete the album'));
    }
  }

  /// Keeps [album] on this phone, after asking how (#4222), or stops
  /// keeping it.
  Future<void> _toggleKeepOnPhone(AlbumItem album) async {
    final kept = KeptAlbumsController.instance;
    if (kept.isKept(album.id)) {
      await kept.stopKeeping(album.id);
      if (mounted) {
        showMessage(context, KeptAlbumsText.noLongerKeptMessage(album.name));
      }
      return;
    }
    final choice = await KeepAlbumDialog.show(
      context,
      albumName: album.name,
      photoCount: album.itemCount,
    );
    if (choice == null || !mounted) return;
    showMessage(context, KeptAlbumsText.downloadingMessage(album.name));
    await kept.keepAlbum(
      albumId: album.id,
      name: album.name,
      originals: choice.originals,
      allowMobileData: choice.allowMobileData,
    );
  }

  void _showAlbumActions(AlbumItem album, Offset position) {
    // A collection holds no albums and picks its own photos, so it trades
    // the sub-album and export entries for its rules and converting (#3570).
    // To-Do (#978) is the Quark's: no rename, delete or convert, and its one
    // setting, how long photos stay, gets an entry of its own.
    final collection = album.isCollection && !_demo;
    final toDo = album.isInbox;
    AlbumActionsMenu(
      onShare: !_demo && !album.isCollection && !toDo && !album.isSharedWithMe
          ? () => _shareAlbum(album)
          : null,
      onGuestUpload:
          !_demo && !album.isCollection && !toDo && !album.isSharedWithMe
          ? () => _guestUploadForAlbum(album)
          : null,
      onRename: toDo ? null : () => _renameAlbum(album),
      onReviewWindow: toDo && !_demo ? () => _editReviewWindow(album) : null,
      onCreateSubAlbum: album.isCollection
          ? null
          : () => _createAlbum(parentId: album.id),
      onEditRules: collection ? () => _editCollection(album) : null,
      onConvert: collection && !toDo ? () => _convertCollection(album) : null,
      onAutoAdd: album.isCollection || _demo ? null : () => _editAutoAdd(album),
      onExport: album.isCollection
          ? null
          : () => _exportPhotos(albumId: album.id),
      onRestoreToPhone: _demo || !SaveToPhoneController.isAvailable
          ? null
          : () => _restoreAlbumToPhone(album),
      onDelete: toDo ? null : () => _deleteAlbum(album),
      // The web leaves caching to the browser, and Demo mode's albums are
      // not on a Quark.
      onKeepOnPhone: kIsWeb || _demo ? null : () => _toggleKeepOnPhone(album),
      isKeptOnPhone: KeptAlbumsController.instance.isKept(album.id),
    ).showAt(context, position);
  }

  /// Shares an owned ordinary album with other household accounts (#1952).
  Future<void> _shareAlbum(AlbumItem album) async {
    final changed = await showAlbumShareSheet(
      context,
      albumId: album.id,
      albumName: album.name,
    );
    if (changed && mounted) {
      unawaited(manualRefresh());
    }
  }

  /// Opens the write-only guest upload link dialog for an owned ordinary album
  /// (#4183).
  Future<void> _guestUploadForAlbum(AlbumItem album) async {
    final changed = await showGuestUploadSheet(
      context,
      albumId: album.id,
      albumName: album.name,
    );
    if (changed && mounted) {
      unawaited(manualRefresh());
    }
  }

  /// Copies albums or the library out as plain files (#3501). [albumId]
  /// starts on that album; without one, the user album showing, else the
  /// whole library.
  Future<void> _exportPhotos({int? albumId}) {
    final showing = _controller.selectedAlbum;
    final start =
        albumId ??
        (showing == null || !showing.isShareable ? null : showing.id);
    return ExportPhotosDialog.show(
      context,
      albums: _controller.albums,
      initialAlbumIds: {?start},
      library: start == null,
      onOpenJobs: () => context.go(AppRoutes.settingsTab(SettingsTab.jobs)),
    );
  }

  /// Plays the selection, or else the photos the grid shows, full screen,
  /// from [startIndex] in that list (#4179, #4358).
  Future<void> _playSlideshow({int startIndex = 0}) => SlideshowPage.open(
    context,
    photos: _controller.slideshowPhotos,
    startIndex: startIndex,
    loadSlide: _controller.loadSlideshowSlide,
  );

  /// Shows the selection, or else the photos the grid shows, on a TV (#4191).
  Future<void> _cast() =>
      CastSheet.open(context, photos: _controller.slideshowPhotos);

  @override
  Widget build(BuildContext context) {
    // The split view owns the breakpoint. The page asks which layout it is
    // in because a phone shows the library picker and Grid size in the bar
    // instead of a sidebar above the grid (#4149).
    final compact = QuarkSplitView.isCollapsed(context);
    final screenWidth = MediaQuery.sizeOf(context).width;
    // Below QuarkBarChip.compactBreakpoint (669–678pt), the wide bar has the
    // app-wide trailing controls and no room for the timeline zoom toggle or
    // secondary actions that already fit in PhotosBarBottom's Tools menu.
    final compactChips = QuarkBarChip.isCompact(context);
    // Narrower still, a phone's bar is compact: two actions, and Upload
    // moves to a + button in the corner (#4150).
    final phone = QuarkAppBar.isCompact(context);
    final contentWidth = QuarkSplitView.contentWidthOf(
      context,
      sidebarWidth: _libraryPane.width,
      isSidebarCollapsed: _libraryPane.isCollapsed,
    );
    final columnBounds = PhotoGridConfig.columnBounds(contentWidth);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyC, control: true):
            _copySelectedToClipboard,
        const SingleActivator(LogicalKeyboardKey.keyC, meta: true):
            _copySelectedToClipboard,
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_controller.selectionMode) {
            _controller.exitSelectionMode();
          } else if (_searchOpen) {
            _toggleSearch();
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: ListenableBuilder(
          listenable: _listenable,
          builder: (context, _) {
            final c = _controller;
            final photos = c.photos;
            final smart = c.smartAlbum;
            // Recently deleted is the trash: nothing to upload, select, sort
            // or play there, only each photo's own two buttons.
            final showingDeleted = smart == SmartAlbum.recentlyDeleted;
            final recentError = c.recentError;
            final deletedError = _deleted.error;
            final selectedIds = c.selectedIds;
            // The photos a collage or an animated GIF can take (#4190).
            final montageCount = c.selectionMode
                ? c.selectedMontagePhotos.length
                : 0;
            final album = c.selectedAlbum;
            final albumError = c.albumError;
            final searchError = c.searchError;
            // Favorites and tags narrow the grid (#3567); the file name
            // search has its own strip.
            final filter = c.filter;
            final narrowed = filter.favorites || filter.tagIds.isNotEmpty;
            final filterItems = filter.items(_tags.tags);
            final filterButton = QuarkBarIconButton(
              key: const ValueKey('photos_filter'),
              icon: QuarkIcons.filter,
              tooltip: 'Filter',
              selected: narrowed,
              onPressed: _openFilter,
            );
            final showingFavorites = album == null
                ? smart == null && c.selectedCategory == PhotoCategory.favorites
                : album.isFavorites;

            // Upload and Search live in the second row, beside Tools, so a
            // tablet's top bar keeps room for the page name. Pages without
            // that row carry them in the top bar. The library has the row at
            // every width; a phone has it everywhere, since its title is the
            // way to the albums (#4149), and an album keeps it below
            // PhotosBarBottom.collapseBreakpoint where the album's own bar
            // actions leave no room for Upload and Search in the top row
            // (#6046).
            final narrowAlbumBar =
                screenWidth < PhotosBarBottom.collapseBreakpoint;
            final secondRow =
                (!_demo && (album == null || narrowAlbumBar)) || compact;
            final upload = QuarkBarSplitChip(
              key: const ValueKey('photos_upload'),
              icon: QuarkIcons.upload_rounded,
              label: c.isUploading ? 'Uploading...' : 'Upload',
              onPressed: c.isUploading ? null : _uploadPhotos,
              onSecondaryPressed: c.canChooseUploadDevice
                  ? _uploadToDevice
                  : null,
            );
            final search = QuarkBarIconButton(
              key: const ValueKey('photos_search'),
              icon: QuarkIcons.search,
              tooltip: 'Search',
              selected: _searchOpen,
              onPressed: _toggleSearch,
            );
            final select = QuarkBarIconButton(
              key: const ValueKey('photos_select'),
              icon: QuarkIcons.check_circle_outline,
              tooltip: 'Select',
              onPressed: c.enterSelectionMode,
            );
            // An album selects too, to act on its photos (#4154), but Demo
            // mode's sample albums refuse edits.
            final albumSelect = album != null && !_demo && photos.isNotEmpty
                ? select
                : null;
            // The library selects; an album adds photos as well. The Quark
            // fills system albums itself and refuses edits (#992), and an
            // empty album carries the button in its empty state, so the
            // page never shows two.
            final selectOrAdd = album == null
                ? select
                : album.canAddPhotos && photos.isNotEmpty
                ? QuarkBarChip(
                    key: const ValueKey('photos_add_to_album'),
                    icon: QuarkIcons.add,
                    label: 'Add photos',
                    onPressed: () => _addPhotosTo(album.toAlbumItem()),
                  )
                : null;
            final shareAlbumButton =
                !_demo && !phone && album != null && album.isShareable
                ? QuarkBarIconButton(
                    key: const ValueKey('photos_share_album'),
                    icon: QuarkIcons.share_outlined,
                    tooltip: 'Share album',
                    onPressed: () => _shareAlbum(album.toAlbumItem()),
                  )
                : null;
            final guestUploadButton =
                !_demo && !phone && album != null && album.isShareable
                ? QuarkBarIconButton(
                    key: const ValueKey('photos_guest_upload_link'),
                    icon: QuarkIcons.link,
                    tooltip: 'Guest upload link',
                    onPressed: () => _guestUploadForAlbum(album.toAlbumItem()),
                  )
                : null;
            // Any grid with photos plays as a slideshow (#4179, #4358): the
            // library, a category, search results, or an album. On a phone
            // it sits in the second row's tools. A selection plays from the
            // selection bar.
            final canSlideshow = photos.isNotEmpty;
            final slideshow = canSlideshow && !compactChips
                ? QuarkBarIconButton(
                    key: const ValueKey('photos_slideshow'),
                    icon: QuarkIcons.play_arrow,
                    tooltip: 'Slideshow',
                    onPressed: _playSlideshow,
                  )
                : null;
            final canCast =
                !_demo &&
                CastController.instance.canCast &&
                c.slideshowPhotos.any(CastController.canShow);
            final cast = canCast && !compactChips
                ? QuarkBarIconButton(
                    key: const ValueKey('photos_cast'),
                    icon: QuarkIcons.cast,
                    tooltip: 'Cast to a TV',
                    onPressed: _cast,
                  )
                : null;
            final sort = PhotoSortButton(
              sortField: c.sortField,
              sortOrder: c.sortOrder,
              onChanged: c.setSort,
              stacking: c.stacking,
              onStackingChanged: c.setStacking,
              customOrder: c.customOrder,
              onCustomOrder: c.canArrange && !_demo ? c.showCustomOrder : null,
            );
            // Years, Months and Days under a date sort (#4173): a pinch moves
            // between them, and this is the way for a keyboard. Narrow bars —
            // and album bars under PhotosBarBottom.collapseBreakpoint, where
            // Share, Guest link, Select, and Add photos share the row — have
            // the pinch and no room for three labeled segments (#6046).
            final showZoom =
                c.showsTimeline &&
                !c.selectionMode &&
                !compactChips &&
                (album == null || !narrowAlbumBar);
            final level = c.zoomLevel;
            final zoom = showZoom
                ? QuarkBarSegmentedToggle(
                    key: const ValueKey('photos_zoom'),
                    segments: const [
                      QuarkBarSegment(
                        id: 'years',
                        icon: QuarkIcons.calendar_today_outlined,
                        label: 'Years',
                      ),
                      QuarkBarSegment(
                        id: 'months',
                        icon: QuarkIcons.calendar_month_outlined,
                        label: 'Months',
                      ),
                      QuarkBarSegment(
                        id: 'days',
                        icon: QuarkIcons.grid_view,
                        label: 'Days',
                      ),
                    ],
                    selectedId: level.name,
                    onSelected: (id) =>
                        _zoomTo(PhotoZoomLevel.values.byName(id)),
                  )
                : null;
            // A phone's bar holds two: Search and Select. Upload is the
            // + button and Sort joins the second row (#4150), with an album's
            // Select beside it, and Filter goes in its Tools menu (#3567).
            final actions = showingDeleted
                ? const <Widget>[]
                : phone
                ? [search, ?selectOrAdd]
                : [
                    if (!secondRow) ...[upload, search],
                    ?zoom,
                    ?slideshow,
                    ?cast,
                    ?shareAlbumButton,
                    ?guestUploadButton,
                    ?albumSelect,
                    ?selectOrAdd,
                    if (!compactChips) filterButton,
                    sort,
                  ];
            final timeline = c.timeline;
            Widget thumbnail(BuildContext context, PhotoItem photo) =>
                PhotoThumbnail(
                  url: c.thumbnailUrl(photo.id),
                  asset: c.assetFor(photo.id),
                  path: c.thumbnailSource(photo.id)?.path,
                  serial: c.thumbnailSource(photo.id)?.serial,
                );
            final emptyState = narrowed && !c.quarkUnreachable
                ? const EmptyStateWidget(
                    icon: QuarkIcons.filter,
                    headline: 'No photos match these filters',
                    subtext: 'Clear a filter to see more of your photos.',
                  )
                : c.searchQuery.isNotEmpty
                ? EmptyStateWidget(
                    icon: QuarkIcons.search,
                    headline: 'No photos match "${c.searchQuery}"',
                    subtext: 'Search looks at file names.',
                  )
                : smart == SmartAlbum.recentlyAdded && !c.quarkUnreachable
                ? const EmptyStateWidget(
                    icon: QuarkIcons.schedule_rounded,
                    headline:
                        'No photos added in the last '
                        '${PhotosController.recentlyAddedDays} '
                        'days',
                    subtext:
                        'Photos you upload or back up from '
                        'your phone show here.',
                  )
                : smart == SmartAlbum.sharedLibrary && !c.quarkUnreachable
                ? const EmptyStateWidget(
                    icon: QuarkIcons.group_outlined,
                    headline: 'No photos in the shared library yet',
                    subtext:
                        'Select photos and choose Add to shared library. '
                        'Everyone in it can see them.',
                  )
                : PhotosEmptyState(
                    unreachable: c.quarkUnreachable,
                    showingFavorites: showingFavorites,
                    albumName: album?.name,
                    hostAddress: c.activeHost,
                    onRetry: manualRefresh,
                    onManageHosts: () =>
                        context.go(AppRoutes.settingsTab(SettingsTab.device)),
                    onUploadPhotos: c.isUploading ? null : _uploadPhotos,
                    // Same action as the app bar's Add Photos, and
                    // absent for system albums, collections, and view-only
                    // shared albums (#992, #1952).
                    onAddPhotosToAlbum: album != null && album.canAddPhotos
                        ? () => _addPhotosTo(album.toAlbumItem())
                        : null,
                  );
            final isLoading =
                isInitialLoad ||
                c.albumLoading ||
                c.isSearching ||
                c.isRelisting;
            // Unreachable has its own view in the empty state.
            final error = searchError != null
                ? Errors.message(searchError, 'search your photos')
                : recentError != null
                ? Errors.message(recentError, 'load recently added photos')
                : albumError == null || c.quarkUnreachable
                ? null
                : Errors.message(albumError, 'load the album');
            return QuarkPageScaffold(
              title: 'Photos',
              icon: QuarkIcons.photo_library,
              actions: actions,
              onRefresh: manualRefresh,
              isRefreshing: isRefreshing,
              // The same selection bar Files and the trash swap in (#2311).
              // The library carries a second row with Duplicates in it, by
              // name (#2576); duplicates are found on the Quark, which Demo
              // mode never asks (#1666).
              appBar: c.selectionMode
                  ? FileSelectionBar(
                      selectedCount: selectedIds.length,
                      totalCount: c.selectablePhotoCount,
                      onSelectAll: c.selectAll,
                      onDeselectAll: c.deselectAll,
                      onCancel: c.exitSelectionMode,
                      showDelete: false,
                      title: c.addingToAlbum == null
                          ? null
                          : 'Adding to ${c.addingToAlbum!.name}',
                      actions: [
                        if (c.addingToAlbum != null)
                          QuarkBarChip(
                            key: const ValueKey('photos_selection_done'),
                            icon: QuarkIcons.check,
                            label: 'Done (${selectedIds.length})',
                            keepLabel: true,
                            onPressed: selectedIds.isNotEmpty
                                ? () => _addSelectedTo(c.addingToAlbum!)
                                : null,
                          ),
                      ],
                    )
                  : secondRow
                  ? QuarkAppBar(
                      label: 'Photos',
                      icon: QuarkIcons.photo_library,
                      actions: actions,
                      onRefresh: manualRefresh,
                      isRefreshing: isRefreshing,
                      bottom: PhotosBarBottom(
                        title:
                            album?.name ??
                            smart?.label ??
                            c.mediaType?.label ??
                            'Library',
                        pinnedActions: showingDeleted
                            ? const []
                            : phone
                            ? [sort, ?albumSelect]
                            : [upload, search],
                        onUploadToDevice:
                            !showingDeleted && phone && c.canChooseUploadDevice
                            ? _uploadToDevice
                            : null,
                        onDuplicates: _demo
                            ? null
                            : () => context.go(AppRoutes.photoDuplicates),
                        onBackup: _demo
                            ? null
                            : () => context.go(AppRoutes.photoBackup),
                        onStorage: _demo
                            ? null
                            : () => context.go(AppRoutes.photoStorage),
                        onExport: _demo ? null : _exportPhotos,
                        onTrash:
                            _demo || !AppSettings.instance.hasApp(AppId.files)
                            ? null
                            : () => context.go(AppRoutes.trash),
                        onSlideshow:
                            !showingDeleted && compactChips && canSlideshow
                            ? _playSlideshow
                            : null,
                        onCast: !showingDeleted && compactChips && canCast
                            ? _cast
                            : null,
                        onFilter: !showingDeleted && compactChips
                            ? _openFilter
                            : null,
                        filterActive: narrowed,
                        onLocations: _openLocations,
                        onPickLibrary: compact ? _openLibraryPicker : null,
                        onGridSize: compact ? _openGridSize : null,
                      ),
                    )
                  : null,
              drawer: const AppDrawer(activeSection: QuarkDrawerSection.photos),
              // A phone uploads from the same corner button as Files'
              // Create, into the album showing when there is one (#4150).
              floatingActionButton: phone && !c.selectionMode && !showingDeleted
                  ? QuarkCreateFab(
                      key: const ValueKey('photos_upload_fab'),
                      tooltip: 'Upload',
                      visible: _fabVisible,
                      onPressed: _uploadPhotos,
                    )
                  : null,
              // Every action a single photo has, on the whole selection
              // (#4154). Demo mode's samples only favorite; the rest would
              // ask a Quark.
              bottomBar: c.selectionMode && c.addingToAlbum == null
                  ? PhotoSelectionBar(
                      selectedCount: selectedIds.length,
                      onAddToAlbum: _pickAlbumForSelection,
                      allFavorites: c.selectionAllFavorites,
                      onFavorite: showingFavorites ? null : _favoriteSelection,
                      onDownload: _demo ? null : _downloadSelection,
                      onSaveToPhone: _demo || !SaveToPhoneController.isAvailable
                          ? null
                          : _saveSelectionToPhone,
                      onExport: _demo ? null : _exportSelection,
                      onTag: _tagSelection,
                      // Only a still photo has a location to change, and
                      // Demo mode's samples are not on the Quark.
                      onLocation: _demo || c.selectedPhotoCount == 0
                          ? null
                          : _locateSelection,
                      onAdjustDate: _demo ? null : _adjustSelectionDates,
                      onShare: _demo || selectedIds.isEmpty
                          ? null
                          : _shareSelection,
                      onCopy: _demo ? null : _copySelection,
                      onCollage:
                          !_demo &&
                              montageCount <= MontageConfig.maxCollagePhotos &&
                              montageCount >= MontageConfig.minPhotos
                          ? _makeCollage
                          : null,
                      onAnimation:
                          !_demo &&
                              montageCount <=
                                  MontageConfig.maxAnimationPhotos &&
                              montageCount >= MontageConfig.minPhotos
                          ? _makeAnimation
                          : null,
                      onApplyPreset:
                          _demo ||
                              (selectedIds.isNotEmpty &&
                                  c.selectedPhotoCount == 0)
                          ? null
                          : _applyPresetToSelection,
                      // Only once Copy edits has copied something in the
                      // editor (#4197).
                      onPasteEdits:
                          _demo ||
                              PhotoEditClipboard.instance.value == null ||
                              (selectedIds.isNotEmpty &&
                                  c.selectedPhotoCount == 0)
                          ? null
                          : _pasteEditsToSelection,
                      // The marks are the account's own, on the Quark
                      // (#4487); Demo mode's samples are not there.
                      onArchive: _demo
                          ? null
                          : () => _markSelection(PhotoMark.archived),
                      onPrivate: _demo
                          ? null
                          : () => _markSelection(PhotoMark.private),
                      onAddToSharedLibrary: c.canAddSelectedToShared
                          ? () => _moveSelectionToShared(add: true)
                          : null,
                      onRemoveFromSharedLibrary: c.canRemoveSelectedFromShared
                          ? () => _moveSelectionToShared(add: false)
                          : null,
                      onSlideshow: _playSlideshow,
                      onCast: canCast ? _cast : null,
                      onRemoveFromAlbum: showingFavorites
                          ? () => _favoriteSelection(favorite: false)
                          : album != null && !album.isSystemAlbum
                          ? _removeSelectionFromAlbum
                          : null,
                      removeFromAlbumLabel: showingFavorites
                          ? 'Remove from favorites'
                          : 'Remove from album',
                      onDelete: _demo ? null : _deleteSelection,
                      quarkOnlyDisabledReason: c.selectionHasDevicePhoto
                          ? Errors.selectionHasPhonePhotos
                          : null,
                    )
                  : null,
              body: Column(
                children: [
                  if (_searchOpen && !showingDeleted)
                    PhotosSearchBar(
                      onChanged: c.setSearchQuery,
                      onClose: _toggleSearch,
                    ),
                  if (filterItems.isNotEmpty && !showingDeleted)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: PhotoFilterBar(
                          filters: filterItems,
                          onClear: (id) => c.setFilter(filter.withoutItem(id)),
                          onClearAll: () =>
                              c.setFilter(filter.withoutNarrowing),
                        ),
                      ),
                    ),
                  if (!_demo && !c.selectionMode && !_searchOpen)
                    const PhoneBackupOfferCard(),
                  if (!_demo) const PhoneBackupStatusLine(),
                  if (!_demo) const PhoneBackupPendingLine(),
                  if (c.isFolderFiltered)
                    PhotoFoldersNote(
                      onOpenSettings: () =>
                          context.go(AppRoutes.settingsTab(SettingsTab.device)),
                    ),
                  // Only on the whole library, so an album, a filter, a media
                  // type or a search shows exactly what it asks for (#3497).
                  if (!_demo &&
                      _lookBack.isVisible &&
                      album == null &&
                      smart == null &&
                      !narrowed &&
                      c.mediaType == null &&
                      c.searchQuery.isEmpty &&
                      !c.selectionMode &&
                      c.selectedCategory != PhotoCategory.favorites &&
                      c.selectedCategory != PhotoCategory.mobile)
                    LookBackStrip(
                      years: _lookBack.years,
                      thumbnailBuilder: (context, photo) =>
                          PhotoThumbnail(url: _lookBack.thumbnailUrl(photo.id)),
                      onOpen: _openLookBackPhoto,
                      onDismiss: _dismissLookBackPhoto,
                    ),
                  Expanded(
                    child: UploadDropZone(
                      enabled: !c.isUploading && !showingDeleted,
                      onDrop: _uploadDroppedFiles,
                      child: RefreshIndicator(
                        onRefresh: manualRefresh,
                        child: QuarkSplitView(
                          controller: switch (level) {
                            PhotoZoomLevel.days => _scrollController,
                            PhotoZoomLevel.months => _monthsScrollController,
                            PhotoZoomLevel.years => _yearsScrollController,
                          },
                          // A pinch moves between the zoom levels, and the
                          // scrubber rides the grid's right edge, under a
                          // date sort only (#4173, JN-PH-018).
                          contentBuilder: c.showsTimeline
                              ? (context, content) => Stack(
                                  children: [
                                    PhotoZoomView(
                                      level: level,
                                      onLevelChanged: c.selectionMode
                                          ? (_) {}
                                          : _zoomTo,
                                      child: content,
                                    ),
                                    if (level == PhotoZoomLevel.days &&
                                        timeline.isNotEmpty)
                                      Positioned(
                                        top: 0,
                                        right: 0,
                                        bottom: 0,
                                        child: ValueListenableBuilder<int>(
                                          valueListenable: _topPhoto,
                                          builder: (context, top, _) =>
                                              PhotoTimelineScrubber(
                                                months: timeline,
                                                value: top,
                                                onChangeStart: c.beginScrub,
                                                onChanged: _scrubTo,
                                                onChangeEnd: c.endScrub,
                                              ),
                                        ),
                                      ),
                                  ],
                                )
                              : null,
                          physics: const AlwaysScrollableScrollPhysics(),
                          // A phone gets the library from the bar's
                          // picker chip, so the grid is the first thing
                          // under the bar there (#4149).
                          isSidebarOpen: false,
                          sidebarWidth: _libraryPane.width,
                          isSidebarCollapsed: _libraryPane.isCollapsed,
                          onSidebarWidthChanged: _libraryPane.setWidth,
                          onSidebarCollapsedChanged: _libraryPane.setCollapsed,
                          isSidebarPeeking:
                              _libraryPeeks || c.namingAlbum != null,
                          sidebar: PhotoLibraryNav(
                            onPhotosDropped: _dropOnAlbum,
                            onPhotosDroppedOnNew: _dropOnNewAlbum,
                            onNewAlbumNamed: _nameNewAlbum,
                            controller: c,
                            onShowAlbum: _showAlbum,
                            onCreateAlbum: _createAlbum,
                            onCreateCollection: _demo
                                ? null
                                : _createCollection,
                            onAlbumMenu: _showAlbumActions,
                            onShowSmartAlbum: _showSmartAlbum,
                            onShowMediaType: _showMediaType,
                            showsRecentlyDeleted: !_demo,
                            recentlyDeletedCount: _deleted.count,
                            onOpenCollection: _demo ? null : _openCollection,
                            onOpenLocations: _openLocations,
                            onOpenTrips: _openTrips,
                            sizeControl: PhotoColumnsSlider(
                              columns: c.columns,
                              minColumns: columnBounds.min,
                              maxColumns: columnBounds.max,
                              onColumnsChanged: c.setColumns,
                            ),
                          ),
                          slivers: showingDeleted
                              ? [
                                  TrashedPhotoGrid(
                                    photos: _deleted.photos,
                                    crossAxisCount: PhotoGridConfig.columnsFor(
                                      contentWidth,
                                      c.columns,
                                    ),
                                    isLoading: _deleted.isLoading,
                                    error: deletedError == null
                                        ? null
                                        : Errors.message(
                                            deletedError,
                                            'load the photos in the trash',
                                          ),
                                    busyIds: _deleted.busyIds,
                                    thumbnailBuilder: (context, photo) =>
                                        PhotoThumbnail(
                                          url: _deleted.thumbnailUrl(photo.id),
                                        ),
                                    onRestore: _restoreDeleted,
                                    onDeleteForever: _deleteForever,
                                    emptyState: const EmptyStateWidget(
                                      icon: QuarkIcons.delete_outline,
                                      headline: 'No recently deleted photos',
                                      subtext:
                                          'Photos you delete stay here for '
                                          '${TrashConfig.retentionDays} days '
                                          'before they are gone for good.',
                                    ),
                                  ),
                                ]
                              : [
                                  if (album != null && album.isSharedWithMe)
                                    SliverToBoxAdapter(
                                      child: SharedAlbumBanner(
                                        sharedBy: album.ownerUsername ?? '',
                                        canAddPhotos: album.isContributor,
                                      ),
                                    ),
                                  SubAlbumStrip(
                                    albums: c.subAlbums,
                                    onSelected: (item) => _showAlbum(item.id),
                                    // Called only for an album with a cover.
                                    coverBuilder: (context, album) =>
                                        PhotoThumbnail(
                                          url: c.albumCoverUrl(album.id),
                                        ),
                                  ),
                                  if (level == PhotoZoomLevel.years)
                                    PhotoYearsView(
                                      months: timeline,
                                      crossAxisCount:
                                          PhotoGridConfig.yearColumnsFor(
                                            contentWidth,
                                          ),
                                      isLoading: isLoading,
                                      error: error,
                                      emptyState: emptyState,
                                      thumbnailBuilder: thumbnail,
                                      onYearTap: (year, startIndex) => _zoomTo(
                                        PhotoZoomLevel.months,
                                        year: year,
                                        startIndex: startIndex,
                                      ),
                                      onYearShown: c.loadYear,
                                    )
                                  else if (level == PhotoZoomLevel.months)
                                    PhotoMonthsView(
                                      key: _monthsKey,
                                      months: timeline,
                                      crossAxisCount:
                                          PhotoGridConfig.monthSlotsFor(
                                            contentWidth,
                                          ),
                                      isLoading: isLoading,
                                      error: error,
                                      emptyState: emptyState,
                                      thumbnailBuilder: thumbnail,
                                      onMonthTap: (month) => _zoomTo(
                                        PhotoZoomLevel.days,
                                        month: month,
                                      ),
                                      onMonthShown: c.loadMonth,
                                    )
                                  else
                                    PhotoGrid(
                                      key: _gridKey,
                                      photos: photos,
                                      sections: c.photoSections,
                                      crossAxisCount:
                                          PhotoGridConfig.columnsFor(
                                            contentWidth,
                                            c.columns,
                                          ),
                                      // The album being added to's own photos
                                      // show checked, and cannot be picked
                                      // (#3361).
                                      selectedIds: {
                                        ...selectedIds,
                                        ...c.albumMemberIds,
                                      },
                                      selectionMode: c.selectionMode,
                                      isLoading: isLoading,
                                      error: error,
                                      hasMore: c.hasMore,
                                      isLoadingMore: c.isLoadingMore,
                                      emptyState: emptyState,
                                      thumbnailBuilder: thumbnail,
                                      // Each slot not loaded yet asks for its page
                                      // as it comes into view (#4494).
                                      onPlaceholderShown: c.loadTile,
                                      onTap: (i) => _onPhotoTap(photos, i),
                                      // In an album the menu takes the long press; in
                                      // the library it stays selection (#2276).
                                      onLongPress: (i) =>
                                          c.selectFromLongPress(photos[i].id),
                                      // Many photos in one gesture (#4171): the
                                      // grid reports it, the controller picks.
                                      onRangeSelect: (i) =>
                                          c.selectRangeTo(photos[i].id),
                                      onDragSelectStart: c.beginDragSelection,
                                      onDragSelectUpdate: (indices) =>
                                          c.updateDragSelection([
                                            for (final i in indices)
                                              photos[i].id,
                                          ]),
                                      onSelect: (i) =>
                                          c.selectFromLongPress(photos[i].id),
                                      // A mouse carries photos to an album,
                                      // but for while picking the ones to add
                                      // to one (#5876). The sample library's
                                      // albums take none.
                                      onCarryStart:
                                          !_demo && c.addingToAlbum == null
                                          ? _beginCarry
                                          : null,
                                      onCarryEnd: _endCarry,
                                      // In its custom order an album's photos
                                      // are dragged to move them (#4194).
                                      onReorder: c.customOrder
                                          ? (from, to) => _movePhoto(
                                              photos[from].id,
                                              photos[to].id,
                                            )
                                          : null,
                                      onDragSelectEnd: c.endDragSelection,
                                      longPressOpensMenu:
                                          album != null && !c.selectionMode,
                                      onMenu: _demo
                                          ? null
                                          : album == null
                                          ? (i, position) =>
                                                _showLibraryPhotoActions(
                                                  photos[i],
                                                  position,
                                                )
                                          : (i, position) =>
                                                _showAlbumItemActions(
                                                  album,
                                                  photos[i].id,
                                                  position,
                                                ),
                                      onDoubleTap: (i) =>
                                          _toggleFavorite(photos[i].id),
                                      onStackTap: (i) =>
                                          c.toggleStack(photos[i].id),
                                    ),
                                ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
