import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_collection_controller.dart';
import 'package:quark/controllers/photos_controller.dart' show SelectionOutcome;
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/overlay_history.dart';
import 'package:quark/utils/photo_grid_config.dart';
import 'package:quark/utils/photo_mark_copy.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/photos/photo_thumbnail.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The signed-in account's archive, or its private collection (#4487): a
/// drill-down from Photos at `/photos/archive` or `/photos/private`, so it
/// has a back button rather than the drawer.
///
/// Both open with [PhotoMarkCopy]'s rules above the grid. The archive lists
/// what `GET /photos?collection=archived` returns; its selection unarchives
/// photos or moves them into the private collection. The private collection
/// asks for the account's password first, then lists its photos; its
/// selection takes photos out again. Lock closes it, and so does leaving the
/// page, which also forgets every copy this device kept of what it showed.
///
/// A tap opens a photo in the viewer, whose menu carries the same actions.
class PhotoCollectionPage extends StatefulWidget {
  /// Creates the page for [collection].
  const PhotoCollectionPage({
    required this.collection,
    this.controller,
    this.playVideo = ImageViewerPage.pushVideoPlayer,
    super.key,
  });

  /// [PhotoMark.archived] or [PhotoMark.private].
  final PhotoMark collection;

  /// Overrides the controller, for a test. Null uses the real services.
  final PhotoCollectionController? controller;

  /// Plays a video tapped in the grid; by default, pushes the video player.
  final Future<void> Function(BuildContext context, Uri url, String name)
  playVideo;

  @override
  State<PhotoCollectionPage> createState() => _PhotoCollectionPageState();
}

class _PhotoCollectionPageState extends State<PhotoCollectionPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final PhotoCollectionController _controller =
      widget.controller ??
      PhotoCollectionController(collection: widget.collection);

  final ScrollController _scroll = ScrollController();
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    if (_controller.isPrivate) {
      AppSettings.instance.sessionTokenNotifier.addListener(_onSessionChanged);
      _controller.addListener(_onControllerChanged);
    }
  }

  /// The viewer says when it changed something.
  @override
  bool get refreshesWhenUncovered => false;

  @override
  Future<void> refresh() {
    if (_controller.isPrivate && _controller.isLocked) {
      return Future.value();
    }
    return _controller.load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_controller.isPrivate &&
        (state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden)) {
      _lockPrivateView();
    }
    super.didChangeAppLifecycleState(state);
  }

  void _onSessionChanged() => _lockPrivateView();

  void _onControllerChanged() {
    if (_controller.isLocked) _popAboveSelf();
  }

  void _lockPrivateView() {
    _popAboveSelf();
    if (!_controller.isLocked) {
      unawaited(_controller.lock());
    }
  }

  void _popAboveSelf() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || route.isCurrent) return;
    Navigator.of(context).popUntil((r) => identical(r, route));
  }

  void _onScroll() {
    final position = _scroll.position;
    if (position.pixels >= position.maxScrollExtent * 0.8) {
      _controller.loadMore();
    }
  }

  void _onTap(int index) {
    final photos = _controller.photos;
    if (_controller.selectionMode) {
      _controller.toggleSelection(photos[index].id);
    } else {
      _open(index);
    }
  }

  /// Opens the photo at [index] in the viewer, or a video in the player.
  Future<void> _open(int index) async {
    final video = _controller.videoAt(index);
    if (video != null) {
      await widget.playVideo(context, video.url, video.name);
      return;
    }
    if (_opening) return;
    _opening = true;
    try {
      final (bytes, name, relPath, serial) = await _controller.loadPhotoAt(
        index,
      );
      if (!mounted) return;
      final changed = await pushWithBrowserBack<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => ImageViewerPage(
            bytes: bytes,
            name: name,
            relPath: relPath,
            serial: serial,
            initialIndex: index,
            imageCount: _controller.photos.length,
            totalCount: _controller.total,
            onLoadMore: _controller.loadMore,
            getImageCount: () async => _controller.photos.length,
            onLoadImage: _controller.loadPhotoAt,
            videoAt: _controller.videoAt,
            playVideo: widget.playVideo,
          ),
        ),
      );
      if (changed == true) await manualRefresh();
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'open the photo'));
    } finally {
      _opening = false;
    }
  }

  /// Takes this collection's mark off the selection.
  Future<void> _removeSelected() => _report(
    widget.collection,
    marked: false,
    _controller.removeSelectedFromCollection(),
  );

  /// Moves the archived selection into the private collection, after the
  /// rules are shown and confirmed.
  Future<void> _moveSelectedToPrivate() async {
    final count = _controller.selectedIds.length;
    if (!await confirmPhotoMark(context, PhotoMark.private, count: count)) {
      return;
    }
    await _report(
      PhotoMark.private,
      marked: true,
      _controller.moveSelectedToPrivate(),
    );
  }

  /// Says how a mark on the selection went.
  Future<void> _report(
    PhotoMark mark,
    Future<SelectionOutcome> run, {
    required bool marked,
  }) async {
    final outcome = await run;
    if (!mounted || outcome.total == 0) return;
    showMessage(
      context,
      outcome.failed == 0
          ? PhotoMarkCopy.done(mark, marked: marked, count: outcome.done)
          : Errors.photoMarkSelection(
              outcome.error,
              (photos) => marked
                  ? PhotoMarkCopy.addAction(mark, photos)
                  : PhotoMarkCopy.removeAction(mark, photos),
              failed: outcome.failed,
              total: outcome.total,
            ),
    );
  }

  @override
  void dispose() {
    if (_controller.isPrivate) {
      AppSettings.instance.sessionTokenNotifier.removeListener(
        _onSessionChanged,
      );
      _controller.removeListener(_onControllerChanged);
    }
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    // Leaving the private collection locks it, and forgets what it showed.
    _controller.leave();
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isPrivate = widget.collection == PhotoMark.private;
    final title = isPrivate ? 'Private' : 'Archive';
    final icon = isPrivate
        ? QuarkIcons.lock_outline
        : QuarkIcons.archive_outlined;
    final columns = PhotoGridConfig.columnsFor(
      QuarkSplitView.contentWidthOf(context, isSidebarCollapsed: true),
      PhotoGridConfig.defaultColumns,
    );
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final c = _controller;
        final photos = c.photos;
        final error = c.error;
        final unlockError = c.unlockError;
        return Scaffold(
          key: ValueKey('photo_collection_page_${widget.collection.apiValue}'),
          appBar: c.selectionMode
              ? FileSelectionBar(
                  selectedCount: c.selectedIds.length,
                  totalCount: photos.length,
                  onSelectAll: c.selectAll,
                  onDeselectAll: c.deselectAll,
                  onCancel: c.exitSelectionMode,
                  showDelete: false,
                )
              : ChromeAppBar(
                  title: Text(title),
                  actions: [
                    if (!c.isLocked && photos.isNotEmpty)
                      QuarkBarIconButton(
                        key: const ValueKey('photo_collection_select'),
                        icon: QuarkIcons.check_circle_outline,
                        tooltip: 'Select',
                        onPressed: c.enterSelectionMode,
                      ),
                    if (isPrivate && c.isUnlocked)
                      QuarkBarChip(
                        key: const ValueKey('photo_collection_lock'),
                        icon: QuarkIcons.lock_outline,
                        label: 'Lock',
                        tooltip: 'Lock your private photos',
                        onPressed: c.lock,
                      ),
                  ],
                ),
          bottomNavigationBar: c.selectionMode
              ? PhotoSelectionBar(
                  selectedCount: c.selectedIds.length,
                  // An archived photo unarchives; it can also go private.
                  // A private one only comes out of private (#4487).
                  archived: true,
                  onArchive: isPrivate ? null : _removeSelected,
                  inPrivate: isPrivate,
                  onPrivate: isPrivate
                      ? _removeSelected
                      : _moveSelectedToPrivate,
                )
              : null,
          body: Column(
            children: [
              PhotoCollectionNotice(
                key: const ValueKey('photo_collection_notice'),
                icon: icon,
                message: PhotoMarkCopy.rulesFor(widget.collection),
              ),
              Expanded(
                child: c.isLocked
                    ? VaultPasswordForm(
                        key: const ValueKey('photo_private_unlock'),
                        title: 'Your private photos are locked',
                        message:
                            'Enter the password you sign in with to see '
                            'them. They lock again when you leave.',
                        submitLabel: 'Unlock',
                        isBusy: c.isUnlocking,
                        error: unlockError == null
                            ? null
                            : Errors.privateUnlock(unlockError),
                        onSubmit: (password, _, [_ = '']) => c.unlock(password),
                      )
                    : RefreshIndicator(
                        onRefresh: manualRefresh,
                        child: CustomScrollView(
                          controller: _scroll,
                          physics: const AlwaysScrollableScrollPhysics(),
                          slivers: [
                            PhotoGrid(
                              photos: photos,
                              crossAxisCount: columns,
                              selectedIds: c.selectedIds,
                              selectionMode: c.selectionMode,
                              isLoading: isInitialLoad || c.isLoading,
                              error: error == null
                                  ? null
                                  : Errors.message(
                                      error,
                                      isPrivate
                                          ? 'load your private photos'
                                          : 'load your archive',
                                    ),
                              hasMore: c.hasMore,
                              isLoadingMore: c.isLoadingMore,
                              emptyState: EmptyStateWidget(
                                icon: icon,
                                headline: isPrivate
                                    ? 'No private photos'
                                    : 'No archived photos',
                                subtext:
                                    'Select photos in your library to '
                                    '${isPrivate ? 'move them here' : 'archive them'}.',
                              ),
                              thumbnailBuilder: (context, photo) =>
                                  PhotoThumbnail(
                                    url: c.thumbnailUrl(photo.id),
                                    path: c.thumbnailSource(photo.id)?.path,
                                    serial: c.thumbnailSource(photo.id)?.serial,
                                  ),
                              onTap: _onTap,
                              onLongPress: (i) =>
                                  c.enterSelectionMode(photos[i].id),
                              longPressOpensMenu: false,
                            ),
                          ],
                        ),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}
