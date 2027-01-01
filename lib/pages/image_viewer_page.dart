import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/key_photo_controller.dart';
import 'package:quark/controllers/live_photo_controller.dart';
import 'package:quark/controllers/photo_bytes_cache.dart';
import 'package:quark/controllers/photo_dates_controller.dart';
import 'package:quark/controllers/photo_edit_clipboard.dart';
import 'package:quark/controllers/photo_tags_controller.dart';
import 'package:quark/controllers/save_to_phone_controller.dart';
import 'package:quark/models/download_strip.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_date.dart';
import 'package:quark/models/photo_edit_tool.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/widgets/photos/show_photo_location_dialog.dart';
import 'package:quark/models/photo_tag.dart';
import 'package:quark/models/save_to_phone.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/router.dart';
import 'package:quark/controllers/file_browser_controller.dart';
import 'package:quark/services/album_service.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/photo_disk_cache.dart';
import 'package:quark/services/photo_visibility_service.dart';
import 'package:quark/services/private_photo_purge.dart';
import 'package:quark/services/favorites_service.dart';
import 'package:quark/services/gyroscope_service.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/services/video_frames.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/utils/photo_mark_copy.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/services/photo_jpeg_download.dart'
    show offersJpegDownload, otherFormatDownloadLabel;
import 'package:quark/widgets/sharing/show_share_sheet.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark/widgets/image_viewer/current_photo.dart';
import 'package:quark/widgets/image_viewer/desktop_body.dart';
import 'package:quark/widgets/image_viewer/hdr_photo_layer.dart' as hdr_layer;
import 'package:quark/widgets/image_viewer/live_motion_copy.dart';
import 'package:quark/widgets/image_viewer/image_viewer_app_bar.dart';
import 'package:quark/widgets/image_viewer/image_viewer_more_menu.dart';
import 'package:quark/widgets/image_viewer/mobile_body.dart';
import 'package:quark/widgets/image_viewer/neighbor_photo.dart';
import 'package:quark/widgets/image_viewer/photo_area.dart';
import 'package:quark/widgets/image_viewer/photo_pull.dart';
import 'package:quark/widgets/image_viewer/viewer_backdrop.dart';
import 'package:quark/widgets/image_viewer/viewer_chrome.dart';
import 'package:quark/widgets/image_viewer/photo_caption_section.dart';
import 'package:quark/widgets/image_viewer/photo_tags_section.dart';
import 'package:quark/widgets/image_viewer/projected_photo.dart';
import 'package:quark/widgets/image_viewer/shortcut_row.dart';
import 'package:quark/widgets/image_viewer/video_page_card.dart';
import 'package:quark/pages/key_photo_page.dart';
import 'package:quark/pages/photo_edit_page.dart';
import 'package:quark/pages/video_viewer_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:quark/widgets/photos/date/photo_date_edit_dialog.dart';
import 'package:quark/widgets/photos/album_picker_sheet.dart';
import 'package:quark/widgets/photos/photo_tag_sheet.dart';
import 'package:quark/widgets/photos/export/export_folder_dialog.dart';
import 'package:quark/widgets/photos/export/photo_export_sheet.dart';
import 'package:quark/widgets/photos/save_to_phone/save_to_phone_dialog.dart';
import 'package:quark/utils/quark_widget_items.dart';
import 'package:quark/utils/shared_library_copy.dart';
import 'package:quark/utils/thumbnail_version.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/embedded_file_viewer_header.dart';
import 'package:quark_icons/quark_icons.dart';

const _kSidebarOpenKey = 'photo_viewer_sidebar_open';
const _kSidebarWidthKey = 'sidebar_photo_viewer_width';

// How long the page settles when the keyboard or a chevron turns it.
const _kPageAnimDuration = Duration(milliseconds: 250);

/// A full-screen photo viewer with metadata sidebar (desktop) / bottom drawer
/// (mobile), action toolbar, and keyboard shortcuts.
///
/// On a phone the photo opens full screen on black with the drawer closed;
/// Share, Favorite, Info and Delete sit in a [PhotoViewerActionBar] under
/// it, and Info opens the drawer (#4235). The desktop sidebar remembers
/// whether it was open; the phone's drawer always starts closed.
///
/// Required: [name]. Pass [bytes] when they are already in hand; leave them
/// null with a [relPath] and the viewer opens at once and downloads the photo
/// itself, so the user is not left staring at the page they came from (#1564).
///
/// Optional Quark-device extras (enable metadata, download, delete, album actions):
///   [relPath], [serial].
///
/// Optional context: [sourceAlbum] — when set, the more menu shows
/// "Remove from [Album]" instead of "Add to Album."
///
/// Navigation: pass [initialIndex], [imageCount], [onLoadImage]. A list the
/// caller loads a page at a time also passes [totalCount] and [onLoadMore].
/// A caller that learns the list only after opening (Files, listing the
/// photo's folder) rebuilds the viewer with the new [imageCount] and
/// [initialIndex]; the photo on screen stays and moves to that place (#3379).
/// Keyboard: ← → navigate, Escape closes, i toggles the info, f toggles
/// favorite, r rotates 90° CW. The viewer takes the keyboard focus once its
/// route is in, whatever it was opened from (#3360).
///
/// Touch: a swipe sideways turns the page, a double-tap zooms in around the
/// tap and back out, and a swipe down closes the viewer (#3358). On a phone a
/// tap hides and shows the bars, and a swipe up opens the info, which a swipe
/// down then closes before the viewer (#5723).
///
/// Videos: a caller whose list holds videos beside its photos (Photos, #3428)
/// passes [videoAt]. A step onto a video loads no bytes: its page is a play
/// card, and Play hands its URL to [playVideo]. A photo's own actions —
/// rotate, favorite, metadata, the menu — are off on a video's page.
///
/// Preview first: a caller whose loaders hand over a screen-sized preview
/// rather than the original passes [loadOriginal]. The viewer then fetches
/// the original only once the user zooms in, and swaps it in place of the
/// preview, which has the same shape, so nothing moves (#4220). Copying the
/// photo copies the original too; download and share already go to the Quark
/// for the file itself.
class ImageViewerPage extends StatefulWidget {
  final Uint8List? bytes;
  final String name;
  final int initialIndex;
  final int imageCount;

  /// Returns (bytes, name, relPath, serial). relPath and serial may be null
  /// for local-device assets that have no Quark path.
  final Future<(Uint8List?, String, String?, String?)> Function(int index)?
  onLoadImage;

  /// Warms whatever cache backs [onLoadImage] for [index], in the background.
  ///
  /// Separate from [onLoadImage] because a prefetch must stay invisible: it
  /// may not show the user anything, and it may not react to a failure the way
  /// a navigation does (a 404 on a photo the user never asked for is not a
  /// reason to refetch the grid behind them).
  ///
  /// The bytes it returns, the ones [onLoadImage] will, are shown while a
  /// swipe drags the photo in (#5723); null leaves that page black until the
  /// photo loads.
  final Future<Uint8List?> Function(int index)? onPrefetchImage;

  /// Downloads the photo a viewer opened without [bytes] shows first. Null
  /// downloads the original with `FilesService.downloadFileBytes`.
  final Future<Uint8List?> Function(String relPath, {String? serial})?
  loadBytes;

  /// Downloads the original of a photo when what [loadBytes] and
  /// [onLoadImage] hand over is a preview of it; null when they already hand
  /// over the original. Called when the user zooms in, and for a copy.
  final Future<Uint8List?> Function(String relPath, {String? serial})?
  loadOriginal;

  /// Reads how many photos [onLoadImage] can load now, after each step.
  final Future<int> Function()? getImageCount;

  /// How many photos the list holds in all, pages the caller has not loaded
  /// yet included. Null when [imageCount] already counts every one.
  ///
  /// The counter shows this rather than [imageCount], so a library whose
  /// first page of fifty is loaded does not read "41 / 50" (#3357).
  final int? totalCount;

  /// Loads the caller's next page of the list, so [getImageCount] grows.
  ///
  /// Called while the user nears the last loaded photo and [totalCount] says
  /// there are more, and awaited when a step lands past the last one.
  final Future<void> Function()? onLoadMore;

  /// Called with the index of each photo the viewer steps to, once it is on
  /// screen, so a caller can keep the address bar on it.
  final ValueChanged<int>? onImageShown;

  /// Relative path on the Quark device (enables metadata & server actions).
  final String? relPath;

  /// Device serial (paired with [relPath]).
  final String? serial;

  /// Album the user navigated from — makes the more menu show
  /// "Remove from [Album]" instead of "Add to Album."
  final PhotoAlbum? sourceAlbum;

  /// The household's shared library (#4181), and what moves a photo into it
  /// when `add`, or back out. The more menu offers the move only with both,
  /// and only for a library that is on.
  final SharedLibrary sharedLibrary;
  final Future<void> Function(
    ({String serial, String relPath}) photo, {
    required bool add,
  })?
  moveToShared;

  /// Where the item at an index streams from when it is a video, or null for
  /// a photo. A video's page is never loaded through [onLoadImage].
  final ({Uri url, String name})? Function(int index)? videoAt;

  /// Plays a video from [videoAt]; by default, pushes the video player.
  final Future<void> Function(BuildContext context, Uri url, String name)
  playVideo;

  /// Closes the viewer: its close button, Escape, a system back, and a
  /// delete. Null pops the route this viewer was pushed on with whether the
  /// list behind it changed.
  final VoidCallback? onClose;

  /// Plays the list this viewer was opened from, starting at the photo on
  /// screen. Null leaves Slideshow out of the menu (#4358).
  final void Function(int startIndex)? onSlideshow;

  /// Saves a photo that is not a file on the Quark, as one in a chat message
  /// (#5836), to this device. Null leaves "Save to device" out.
  final VoidCallback? onSaveToDevice;

  /// Saves such a photo to the reader's own files. Null leaves "Save to my
  /// files" out.
  final VoidCallback? onSaveToFiles;

  /// Whether this screen can show a photo's HDR gain map; by default, reads
  /// the browser's media query or the cached mobile display capability
  /// (#4193, #4502).
  final bool Function() screenShowsHdr;

  /// Refreshes [screenShowsHdr] asynchronously from the native display when
  /// needed (such as iOS 17+ EDR headroom, #4502).
  final Future<bool> Function() refreshScreenShowsHdr;

  /// Whether this platform's HDR photo layer can decode original HEIC bytes
  /// directly with their gain map (#4502).
  final bool Function() supportsHdrHeic;

  /// Downloads the unconverted original file bytes for an HDR HEIC photo so
  /// the native HDR layer receives the gain map without replacing the JPEG
  /// preview Flutter renders (#4502).
  final Future<Uint8List?> Function(String relPath, {String? serial})
  loadHdrOriginal;

  /// A tags controller to use instead of the viewer's own, for a test. The
  /// viewer disposes it either way.
  @visibleForTesting
  final PhotoTagsController? photoTags;

  /// Reads the metadata of the photo on screen. A test passes a fake.
  final Future<PhotoMetadata> Function(String relPath, {String? serial})
  getPhotoMetadata;

  /// Saves the caption of the photo on screen and answers it as stored
  /// (#4176). A test passes a fake.
  final Future<String> Function(
    String relPath, {
    String? serial,
    required String caption,
  })
  savePhotoCaption;

  /// Optional gyroscope source for moving the phone to look around in
  /// panoramas and 360 photos (#4506). Defaults to [GyroscopeService.instance].
  @visibleForTesting
  final GyroscopeSource? gyroscope;

  const ImageViewerPage({
    super.key,
    this.bytes,
    required this.name,
    this.initialIndex = 0,
    this.imageCount = 1,
    this.onLoadImage,
    this.onPrefetchImage,
    this.loadBytes,
    this.loadOriginal,
    this.getImageCount,
    this.totalCount,
    this.onLoadMore,
    this.onImageShown,
    this.relPath,
    this.serial,
    this.sourceAlbum,
    this.sharedLibrary = const SharedLibrary.off(),
    this.moveToShared,
    this.videoAt,
    this.playVideo = pushVideoPlayer,
    this.onClose,
    this.onSlideshow,
    this.onSaveToDevice,
    this.onSaveToFiles,
    this.screenShowsHdr = hdr_layer.screenShowsHdr,
    this.refreshScreenShowsHdr = hdr_layer.refreshScreenShowsHdr,
    this.supportsHdrHeic = hdr_layer.supportsHdrHeic,
    this.loadHdrOriginal = FilesService.downloadOriginalBytes,
    this.photoTags,
    this.getPhotoMetadata = FilesService.getPhotoMetadata,
    this.savePhotoCaption = FilesService.savePhotoCaption,
    this.gyroscope,
  });

  /// Pushes the video player for [url] over the viewer.
  static Future<void> pushVideoPlayer(
    BuildContext context,
    Uri url,
    String name,
  ) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => VideoViewerPage(url: url, name: name),
    ),
  );

  @override
  State<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends State<ImageViewerPage>
    with SingleTickerProviderStateMixin {
  late int _currentIndex;

  // The photos either side of the one on screen, by index, for a swipe to
  // drag in (#5723).
  final Map<int, Uint8List> _neighborBytes = {};

  // Null until the viewer's own download of [ImageViewerPage.relPath] lands.
  Uint8List? _currentBytes;
  // Whether [_currentBytes] are the photo's original rather than a preview
  // of it; always true without [ImageViewerPage.loadOriginal].
  late bool _showingOriginal;
  // The original's download for the photo on screen, while it runs.
  Future<void>? _loadingOriginal;
  // Original HEIC bytes carrying the gain map for [HdrPhotoLayer], kept
  // separate from [_currentBytes] so Flutter keeps decoding the JPEG preview
  // (#4502).
  Uint8List? _hdrOriginalBytes;
  // The HDR HEIC original download for the photo on screen, while it runs.
  Future<void>? _loadingHdrOriginal;
  String? _loadError;
  late String _currentName;
  late String? _currentRelPath;
  late String? _currentSerial;

  // The video on screen, when the page is one (#3428); null for a photo.
  ({Uri url, String name})? _currentVideo;
  bool _loading = false;
  late int _liveImageCount;

  // The photo most recently asked for. A download whose target no longer
  // matches this has been superseded by a later swipe and drops its result.
  late int _targetIndex;

  // Unified photo-info open state across compact (drawer) and wide (sidebar)
  // viewports so folding or unfolding across 600pt keeps info open or closed
  // (#6045). A phone still starts closed (#4235), and a wide standalone viewer
  // remembers its preference across visits.
  bool _infoOpen = false;
  bool _infoInitialized = false;
  bool _openedOnDesktop = false;
  bool _infoToggled = false;
  // Keeps PhotoArea (and PageView's scroll position) mounted when switching
  // between MobileBody and DesktopBody across 600pt (#6045).
  final GlobalKey _photoAreaKey = GlobalKey();
  // Keeps PhotoCaptionSection's draft text alive across 600pt for the same
  // photo, while still resetting when stepping to another photo (#6045).
  String? _captionTarget;
  GlobalKey _captionKey = GlobalKey();
  // Whether a tap has hidden the phone's bars, until the next one (#5723).
  bool _barsHidden = false;
  // How far a swipe has pulled the photo down, for what fades with it.
  final _pull = ValueNotifier<PhotoPull>(photoAtRest);
  // Whether an HDR photo shows in HDR, where the screen can; the badge
  // switches it for the rest of this viewer's photos (#4193).
  bool _hdrOn = true;
  double _sidebarWidth = DesktopBody.defaultSidebarWidth;
  bool _isFavorite = false;
  int _rotationQuarters = 0; // 0/1/2/3 × 90°

  // Set to true whenever the photo list in the caller may need a refresh
  // (photo deleted, or album membership changed). Returned via pop().
  bool _listChanged = false;
  late AnimationController _rotationAnim;
  late Animation<double> _rotationValue;

  PhotoMetadata? _metadata;
  bool _metadataLoading = false;

  /// Whether the caption of the photo on screen is being saved, and why the
  /// last save failed (#4176). Both reset when the viewer steps on.
  bool _captionSaving = false;
  Object? _captionError;

  /// Every account's tags on the photo on screen, for the info panel's Tags
  /// section, and the account's own for editing them (#3567).
  late final PhotoTagsController _tags =
      widget.photoTags ?? PhotoTagsController();

  /// Corrects the capture date of the photo on screen, and undoes it
  /// (#4174).
  final PhotoDatesController _dates = PhotoDatesController();

  // Whether a panorama or a 360 photo is shown as its plain image rather
  // than looked around in (#4192). Every photo opens looking around.
  bool _viewFlat = false;

  // Whether the device has a gyroscope and the user turned phone-motion look
  // on for the photo on screen (#4506). Always off by default.
  bool _gyroAvailable = false;
  bool _motionLook = false;
  Stream<Offset>? _lookDeltas;

  GyroscopeSource get _gyroscope =>
      widget.gyroscope ?? GyroscopeService.instance;

  // The motion of the Live Photo on screen.
  late final LivePhotoController _live;
  // Whether the photo on screen was stepped to, which earns its motion hint,
  // rather than opened from the grid.
  bool _steppedTo = false;

  /// Why the current photo's video will not play, for the badge.
  String? _liveVideoError;

  /// Whether a paired clip plays without sound. Kept from photo to photo
  /// while the viewer is open.
  bool _liveVideoMuted = false;

  SharedPreferences? _prefs;
  final _focusNode = FocusNode(debugLabel: 'ImageViewerPage');

  // The route this viewer is on, watched for the end of its transition.
  ModalRoute<Object?>? _route;

  // The next page of the caller's list, while it loads.
  Future<void>? _loadingMore;

  // Zoom/pan state of the photo. Swipe-to-navigate only applies while the
  // photo sits at 1x; once zoomed, a horizontal drag pans the photo, and the
  // downscaled decode stops being enough so the full-resolution one is worth
  // paying for.
  final _zoomController = TransformationController();
  bool _zoomedIn = false;
  late PageController _pageController;

  final _drawerController = DraggableScrollableController();

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _targetIndex = widget.initialIndex;
    _currentBytes = widget.bytes;
    _showingOriginal = widget.loadOriginal == null;
    _currentName = widget.name;
    _currentRelPath = widget.relPath;
    _currentSerial = widget.serial;
    _liveImageCount = widget.imageCount;
    _pageController = PageController(initialPage: widget.initialIndex);
    _zoomController.addListener(_onZoomChanged);
    _live = LivePhotoController()..addListener(_onLiveChanged);
    _tags.addListener(_onTagsChanged);

    _rotationAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 250),
    );
    _rotationValue = Tween<double>(begin: 0, end: 0).animate(_rotationAnim);

    _initPrefs();
    unawaited(_refreshHdrCapability());
    unawaited(_checkGyroscope());
    _prefetchNeighbors();
    if (_currentBytes == null) _loadOwnBytes();
  }

  /// Queries the platform's HDR display capability once on open and loads the
  /// HDR source if the current photo qualifies once the answer arrives (#4502).
  Future<void> _refreshHdrCapability() async {
    final wasSupported = widget.screenShowsHdr();
    await widget.refreshScreenShowsHdr();
    if (!mounted) return;
    final nowSupported = widget.screenShowsHdr();
    if (nowSupported == wasSupported) return;
    setState(() {});
    if (_canShowHdr && _hdrOn) unawaited(_loadHdrSource());
  }

  Future<void> _checkGyroscope() async {
    final available = await _gyroscope.isAvailable();
    if (!mounted || !available) return;
    setState(() => _gyroAvailable = true);
  }

  void _setMotionLook(bool enabled) {
    _motionLook = enabled && _gyroAvailable;
    _lookDeltas = _motionLook ? (_lookDeltas ?? _gyroscope.lookDeltas()) : null;
  }

  /// Downloads the photo for a viewer opened without its bytes. A failure
  /// stays on screen in place of the photo — there is no other photo to fall
  /// back to.
  Future<void> _loadOwnBytes() async {
    Uint8List? bytes;
    Object? error;
    try {
      final load = widget.loadBytes ?? FilesService.downloadFileBytes;
      bytes = await load(_currentRelPath ?? '', serial: _currentSerial);
    } catch (e) {
      error = e;
    }
    // A zoom while the preview was on its way may have put the original up.
    if (!mounted || _currentBytes != null) return;
    setState(() {
      _currentBytes = bytes;
      if (bytes == null) _loadError = Errors.message(error, 'load the photo');
    });
  }

  /// Takes up a list the caller learned after opening: the count at once, and
  /// the photo's place in it once the page view holds that many pages. The
  /// photo was the only one until now, so nothing the user did is undone.
  @override
  void didUpdateWidget(ImageViewerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.imageCount == oldWidget.imageCount &&
        widget.initialIndex == oldWidget.initialIndex) {
      return;
    }
    _liveImageCount = widget.imageCount;
    _neighborBytes.clear();
    final index = widget.initialIndex;
    if (_currentIndex != oldWidget.initialIndex ||
        _targetIndex != _currentIndex ||
        index == _currentIndex) {
      return;
    }
    // Until the next frame lays out the new pages, the page view cannot
    // scroll to [index]; the photo stays on page 0 for that frame rather
    // than leaving a spinner there.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _currentIndex != oldWidget.initialIndex) return;
      if (_targetIndex != _currentIndex) return;
      setState(() => _currentIndex = _targetIndex = index);
      if (_pageController.hasClients) _pageController.jumpToPage(index);
      _prefetchNeighbors();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isEmbedded = EmbeddedFilePaneScope.maybeOf(context) != null;
    if (!_infoInitialized) {
      _infoInitialized = true;
      _openedOnDesktop = !isEmbedded && _isDesktop;
      _infoOpen = _openedOnDesktop;
    }
    if (isEmbedded) {
      _route?.animation?.removeStatusListener(_onRouteAnimation);
      _route = null;
      return;
    }
    final route = ModalRoute.of(context);
    if (route == _route) return;
    _route?.animation?.removeStatusListener(_onRouteAnimation);
    _route = route;
    route?.animation?.addStatusListener(_onRouteAnimation);
  }

  /// Takes the keyboard focus once the route has finished coming in.
  ///
  /// `autofocus` alone is not enough. Opened from a search, the search field
  /// is a DOM input on the web, and the route taking the focus closes it; the
  /// browser's focus falls to the page body, and the engine reports the
  /// Flutter view unfocused, which parks the framework's focus on the root
  /// scope — out of this viewer, so Esc and f went nowhere until the photo
  /// was clicked (#3360). Asking again after the transition, when that has
  /// all happened, moves the focus back in and has the engine focus the view.
  void _onRouteAnimation(AnimationStatus status) {
    if (status.isCompleted && mounted) _focusNode.requestFocus();
  }

  @override
  void dispose() {
    _setMotionLook(false);
    _route?.animation?.removeStatusListener(_onRouteAnimation);
    _live
      ..removeListener(_onLiveChanged)
      ..dispose();
    _rotationAnim.dispose();
    _focusNode.dispose();
    _drawerController.dispose();
    _tags
      ..removeListener(_onTagsChanged)
      ..dispose();
    _dates.dispose();
    _zoomController.removeListener(_onZoomChanged);
    _zoomController.dispose();
    _pageController.dispose();
    _pull.dispose();
    super.dispose();
  }

  Future<void> _initPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    _prefs = prefs;
    final sidebarWidth =
        prefs.getDouble(_kSidebarWidthKey) ?? DesktopBody.defaultSidebarWidth;

    // Rotation and favorite state come from the server metadata response for
    // Quark photos; leave them at defaults here and let
    // _loadMetadataForCurrent apply the server values.
    setState(() {
      if (_openedOnDesktop && !_infoToggled) {
        _infoOpen = prefs.getBool(_kSidebarOpenKey) ?? true;
      }
      _sidebarWidth = sidebarWidth;
    });
    _loadMetadata();
  }

  // Rotation is always server-backed. Only Quark photos (with a relPath)
  // support rotation — local device assets have no server path to key on.
  bool get _isQuarkPhoto =>
      _currentRelPath != null && _currentRelPath!.isNotEmpty;

  /// How many pages the viewer offers: the whole list when the caller says
  /// how long it is, not just what it has loaded (#3357).
  int get _pageCount => math.max(widget.totalCount ?? 0, _liveImageCount);

  // Measured from the newest requested photo so the chevrons stay live, and
  // keep stepping, while a download is still in flight.
  bool get _hasPrev => _targetIndex > 0;
  bool get _hasNext => _targetIndex < _pageCount - 1;

  // A PageView carries the swipe so the photo tracks the finger and settles
  // with an animation (#1707). The keyboard and the chevrons drive the same
  // controller so every route to the next photo animates the same way, and
  // jumps instead under reduced motion (#2607).
  //
  // The step counts from the newest requested photo rather than the one on
  // screen, so a second press while the first is still downloading moves on
  // instead of asking for the same photo twice (#1710).
  void _goToPage(int delta) {
    final target = _targetIndex + delta;
    if (target < 0 || target >= _pageCount) return;
    if (!_pageController.hasClients) {
      _navigate(target);
      return;
    }
    if (reduceMotionOf(context)) {
      _pageController.jumpToPage(target);
    } else {
      _pageController.animateToPage(
        target,
        duration: _kPageAnimDuration,
        curve: Curves.easeOut,
      );
    }
  }

  Future<void> _onPageChanged(int index) async {
    if (index == _currentIndex) return;
    await _navigate(index);
    // The load failed, so there are no bytes for the page the finger settled
    // on. Put the view back on the photo we still have — but only once nothing
    // is in flight, because a target that no longer matches what is on screen
    // means the user has swiped on again and this recovery would drag them
    // back off the photo they asked for (#1710).
    if (!mounted || !_pageController.hasClients) return;
    if (_targetIndex != _currentIndex || index == _currentIndex) return;
    _pageController.jumpToPage(_currentIndex);
  }

  // A zoomed photo pans inside the InteractiveViewer, so the PageView has to
  // stop scrolling until it is back at 1x, and the photo has to be decoded
  // again at full resolution. Both start the moment the user pinches, so one flag
  // and one threshold cover them (#1707, #1710). A preview is only as sharp
  // as the screen at 1x, so zooming in is also when the original is fetched
  // (#4220).
  void _onZoomChanged() {
    final zoomed =
        _zoomController.value.getMaxScaleOnAxis() >
        ImageViewerConfig.zoomedInScale;
    if (zoomed == _zoomedIn) return;
    setState(() => _zoomedIn = zoomed);
    if (zoomed) unawaited(_loadOriginal());
  }

  /// Swaps the preview on screen for the photo's original, once it lands.
  /// A failure leaves the preview up: it is still the photo, only softer.
  /// The photo it was fetched for may have been stepped away from by then, so
  /// it is checked against the photo on screen before it goes up.
  Future<void> _loadOriginal() {
    final load = widget.loadOriginal;
    final relPath = _currentRelPath;
    if (load == null || _showingOriginal || relPath == null) {
      return Future.value();
    }
    final serial = _currentSerial;
    return _loadingOriginal ??= () async {
      try {
        final bytes = await load(relPath, serial: serial);
        if (!mounted || bytes == null) return;
        if (relPath != _currentRelPath || serial != _currentSerial) return;
        setState(() {
          _currentBytes = bytes;
          _showingOriginal = true;
        });
      } catch (e) {
        debugPrint('ImageViewerPage: failed to load the original: $e');
      } finally {
        _loadingOriginal = null;
      }
    }();
  }

  /// Downloads the photos either side of this one into the loader's cache,
  /// and the caller's next page of the list once the end of it is in reach.
  ///
  /// The next thing the user does is nearly always "next photo" or "previous
  /// photo", so paying for those while they look at this one is what makes the
  /// step feel instant. Nothing here is awaited, nothing here touches state,
  /// and a failure is swallowed: a photo the user never asked for must not
  /// produce a snackbar, and the widget may well be gone before the download
  /// lands (#1710).
  void _prefetchNeighbors() {
    if (_currentIndex + ImageViewerConfig.prefetchWindow >=
        _liveImageCount - 1) {
      unawaited(_loadMore());
    }
    final prefetch = widget.onPrefetchImage;
    if (prefetch == null) return;
    for (var delta = 1; delta <= ImageViewerConfig.prefetchWindow; delta++) {
      for (final index in [_currentIndex - delta, _currentIndex + delta]) {
        if (index < 0 || index >= _liveImageCount) continue;
        unawaited(_prefetch(prefetch, index));
      }
    }
  }

  /// Fetches the photo at [index] and keeps it to be dragged in, unless the
  /// viewer has moved on or the photo is a video, whose page is a play card.
  Future<void> _prefetch(
    Future<Uint8List?> Function(int index) prefetch,
    int index,
  ) async {
    try {
      final bytes = await prefetch(index);
      if (!mounted || bytes == null || index == _currentIndex) return;
      if (!_isNeighbor(index) || widget.videoAt?.call(index) != null) return;
      if (identical(_neighborBytes[index], bytes)) return;
      setState(() => _neighborBytes[index] = bytes);
    } catch (_) {
      // Nobody asked for this photo yet.
    }
  }

  bool _isNeighbor(int index) =>
      (index - _currentIndex).abs() <= ImageViewerConfig.prefetchWindow;

  /// Moves the viewer to [index], keeping the photo it leaves to show while
  /// that slides away, and dropping the ones out of reach.
  void _setCurrentIndex(int index) {
    if (_currentBytes case final leaving?) {
      _neighborBytes[_currentIndex] = leaving;
    }
    _currentIndex = index;
    _neighborBytes.removeWhere((index, _) => !_isNeighbor(index));
  }

  /// Loads the caller's next page of the list, when it has one, and reads the
  /// count again. Calls made while a page is loading share it.
  Future<void> _loadMore() {
    final onLoadMore = widget.onLoadMore;
    if (onLoadMore == null || _liveImageCount >= _pageCount) {
      return Future.value();
    }
    return _loadingMore ??= () async {
      try {
        await onLoadMore();
        final count = await widget.getImageCount?.call();
        if (mounted && count != null) {
          setState(() => _liveImageCount = count);
        }
      } catch (e) {
        debugPrint('ImageViewerPage: failed to load more photos: $e');
      } finally {
        _loadingMore = null;
      }
    }();
  }

  /// Shows the photo at [newIndex], downloading it first.
  ///
  /// Navigations coalesce: the newest one wins. A request that arrives while
  /// an earlier download is still in flight used to be dropped on the floor,
  /// which meant swiping faster than the network could answer threw away every
  /// swipe but the first — and left [_onPageChanged] snapping the view back to
  /// the photo it already had. Now every request runs, and each one checks
  /// after every await whether the user has since asked for somewhere else; if
  /// they have, it discards its result rather than yanking them back to a
  /// photo they have already passed. The bytes it downloaded still land in
  /// [PhotoBytesCache], so a superseded load is not wasted (#1710).
  Future<void> _navigate(int newIndex) async {
    if (!mounted) return;
    if (newIndex < 0 || newIndex >= _pageCount) return;
    if (widget.onLoadImage == null) return;

    _targetIndex = newIndex;
    setState(() => _loading = true);
    try {
      // A step past the loaded page waits for the next one to arrive.
      if (newIndex >= _liveImageCount) await _loadMore();
      if (!mounted || _targetIndex != newIndex) return;
      final video = widget.videoAt?.call(newIndex);
      if (video != null) {
        _showVideo(newIndex, video);
        return;
      }
      final (bytes, name, relPath, serial) = await widget.onLoadImage!(
        newIndex,
      );
      if (!mounted || _targetIndex != newIndex) return;
      if (bytes == null) {
        final loadedVideo = widget.videoAt?.call(newIndex);
        if (loadedVideo != null) {
          _showVideo(newIndex, loadedVideo);
          return;
        }
        _targetIndex = _currentIndex;
        setState(() => _loading = false);
        _showLoadFailure(null, newIndex);
        return;
      }
      int updatedCount = _liveImageCount;
      if (widget.getImageCount != null) {
        updatedCount = await widget.getImageCount!();
      }
      if (!mounted || _targetIndex != newIndex) return;

      _live.clear();
      _liveVideoError = null;
      _zoomController.value = Matrix4.identity();
      // Reset rotation and favorite to defaults; _loadMetadataForCurrent
      // will apply server-persisted values once metadata arrives.
      _steppedTo = true;
      setState(() {
        _setCurrentIndex(newIndex);
        _currentVideo = null;
        _currentBytes = bytes;
        _showingOriginal = widget.loadOriginal == null;
        _loadingOriginal = null;
        _hdrOriginalBytes = null;
        _loadingHdrOriginal = null;
        _currentName = name;
        _currentRelPath = relPath;
        _currentSerial = serial;
        _liveImageCount = updatedCount;
        _loading = false;
        _metadata = null;
        _viewFlat = false;
        _setMotionLook(false);
        _isFavorite = false;
        _rotationQuarters = 0;
        _rotationValue = Tween<double>(begin: 0, end: 0).animate(_rotationAnim);
      });
      _loadMetadataForCurrent();
      _prefetchNeighbors();
      widget.onImageShown?.call(newIndex);
    } catch (e) {
      debugPrint('ImageViewerPage: failed to load image $newIndex: $e');
      if (!mounted || _targetIndex != newIndex) return;
      _targetIndex = _currentIndex;
      setState(() => _loading = false);
      _showLoadFailure(e, newIndex);
    }
  }

  /// Puts the video at [index] on screen as its play card. Nothing is
  /// downloaded, and with no Quark path on the page, the photo's actions and
  /// metadata stay off (#3428).
  void _showVideo(int index, ({Uri url, String name}) video) {
    _live.clear();
    _zoomController.value = Matrix4.identity();
    setState(() {
      _setCurrentIndex(index);
      _currentVideo = video;
      _currentBytes = null;
      _hdrOriginalBytes = null;
      _loadingHdrOriginal = null;
      _loadError = null;
      _currentName = video.name;
      _currentRelPath = null;
      _currentSerial = null;
      _loading = false;
      _metadata = null;
      _viewFlat = false;
      _setMotionLook(false);
      _isFavorite = false;
      _rotationQuarters = 0;
      _rotationValue = Tween<double>(begin: 0, end: 0).animate(_rotationAnim);
    });
    if (_tags.photo != null) _tags.clearPhoto();
    _prefetchNeighbors();
    widget.onImageShown?.call(index);
  }

  /// Tells the user a photo wouldn't load, and offers another go at it.
  ///
  /// A 404 is the one answer that means the photo really is gone, so it gets
  /// the "no longer there" copy and no retry. Everything else — a dropped
  /// request, a busy Quark, a list that moved underneath us — is worth trying
  /// again, so the snackbar carries a Retry rather than stranding the viewer
  /// on the photo it was already showing (#1708).
  void _showLoadFailure(Object? error, int newIndex) {
    final gone = error is ApiException && error.statusCode == 404;
    showMessage(
      context,
      Errors.message(error, 'load the photo'),
      action: gone
          ? null
          : SnackBarAction(label: 'Retry', onPressed: () => _retry(newIndex)),
    );
  }

  /// Tries the photo at [index] again. A failed step put the view back on the
  /// photo it still had, so the retry turns the page the way a step does;
  /// loading without turning it left the photo on a page nobody was looking
  /// at, and a spinner under a counter that said it had arrived (#3486).
  void _retry(int index) {
    final onPage =
        _pageController.hasClients && _pageController.page?.round() == index;
    onPage ? _navigate(index) : _goToPage(index - _targetIndex);
  }

  Future<void> _loadMetadata() => _loadMetadataForCurrent();

  void _onTagsChanged() {
    if (mounted) setState(() {});
  }

  /// The photo on screen as the tags service names it, or null for one with
  /// no Quark path.
  PhotoTagTarget? get _tagTarget {
    final relPath = _currentRelPath;
    if (relPath == null || relPath.isEmpty) return null;
    return (serial: _currentSerial ?? '', relPath: relPath);
  }

  /// Opens the tag editor on the photo on screen (#3567). A change marks the
  /// list behind the viewer for a refresh, since a grid filtered by tag may
  /// have gained or lost it.
  Future<void> _editTags() async {
    final target = _tagTarget;
    if (target == null) return;
    if (await PhotoTagSheet.show(
      context,
      controller: _tags,
      photos: [target],
    )) {
      _listChanged = true;
    }
  }

  /// Opens the location editor on the photo on screen (#4175), offered only
  /// to an account that can write to it. A change reloads the metadata, so
  /// the info panel shows the location now in use.
  Future<void> _editLocation() async {
    final target = _tagTarget;
    final exif = _metadata?.exif;
    if (target == null) return;
    final changed = await showPhotoLocationDialog(
      context,
      photos: [target],
      latitude: exif?.latitude,
      longitude: exif?.longitude,
      canRemove: exif?.hasLocation ?? false,
      canRevert: _metadata?.locationOverridden ?? false,
    );
    if (changed && mounted) await _loadMetadataForCurrent();
  }

  /// Saves [caption] as the caption of the photo on screen (#4176). The
  /// panel shows the caption as the Quark stored it; a failure keeps what
  /// was there and says why.
  Future<void> _saveCaption(String caption) async {
    final relPath = _currentRelPath;
    final serial = _currentSerial;
    if (relPath == null || _metadata == null) return;
    setState(() {
      _captionSaving = true;
      _captionError = null;
    });
    try {
      final saved = await widget.savePhotoCaption(
        relPath,
        serial: serial,
        caption: caption,
      );
      if (!mounted || relPath != _currentRelPath) return;
      setState(() {
        _metadata = _metadata?.withCaption(saved);
        _captionSaving = false;
      });
      // A search over the list behind the viewer may now match it or not.
      _listChanged = true;
    } catch (e) {
      if (!mounted || relPath != _currentRelPath) return;
      setState(() {
        _captionSaving = false;
        _captionError = e;
      });
    }
  }

  /// Opens Edit date and time on the photo on screen (#4174), applies what
  /// was chosen on the Quark, and offers Undo. The file is never changed. A
  /// change marks the list behind the viewer for a refresh, since the photo
  /// may sort into another month.
  Future<void> _editDate() async {
    final target = _tagTarget;
    final meta = _metadata;
    if (target == null || meta == null) return;
    final action = await PhotoDateEditDialog.show(
      context,
      date: meta.date,
      fallback: meta.mtime,
    );
    if (action == null || !mounted) return;
    final result = await _dates.apply([target], action);
    if (!mounted) return;
    if (result == null) {
      showMessage(context, Errors.message(_dates.error, 'change the date'));
      return;
    }
    if (result.changed == 0) return;
    _listChanged = true;
    await _loadMetadataForCurrent();
    if (!mounted) return;
    showMessage(
      context,
      action.kind == PhotoDateActionKind.revert
          ? "Showing the camera's date again"
          : 'Date changed',
      action: SnackBarAction(
        key: const ValueKey('photo_date_undo'),
        label: 'Undo',
        onPressed: _undoDate,
      ),
    );
  }

  /// Puts back the date the last edit replaced.
  Future<void> _undoDate() async {
    final result = await _dates.undo();
    if (!mounted) return;
    if (result == null) {
      showMessage(context, Errors.message(_dates.error, 'undo the change'));
      return;
    }
    await _loadMetadataForCurrent();
  }

  Future<void> _loadMetadataForCurrent() async {
    final relPath = _currentRelPath;
    final tagTarget = _tagTarget;
    if (relPath == null || tagTarget == null) {
      if (_tags.photo != null) _tags.clearPhoto();
      return;
    }
    unawaited(_tags.loadPhoto(tagTarget));
    setState(() {
      _metadataLoading = true;
      _captionSaving = false;
      _captionError = null;
    });
    try {
      final meta = await widget.getPhotoMetadata(
        relPath,
        serial: _currentSerial,
      );
      // The viewer may have stepped on while this was in flight.
      if (!mounted || relPath != _currentRelPath) return;
      // Apply server-persisted rotation and favorite state for this photo.
      final quarters = meta.rotationQuarters.clamp(0, 3);
      setState(() {
        _metadata = meta;
        _metadataLoading = false;
        _isFavorite = meta.isFavorite;
        _rotationQuarters = quarters;
        _rotationValue = Tween<double>(
          begin: quarters * math.pi / 2,
          end: quarters * math.pi / 2,
        ).animate(_rotationAnim);
      });
      // The gain map is only in the original, not in a preview.
      if (_canShowHdr && _hdrOn) unawaited(_loadHdrSource());
      final embedded = meta.motionVideo;
      final motionUrl = _motionUrlOf(meta, relPath);
      if (motionUrl == null) {
        if (embedded == null) return;
        _live.clear();
        setState(
          () =>
              _liveVideoError = Errors.motionVideoUnavailable(embedded.reason),
        );
        return;
      }
      _liveVideoError = null;
      unawaited(_live.load(motionUrl, hint: _steppedTo));
      final keyFrame = meta.keyFrame;
      if (keyFrame != null && keyFrame.needsImage && keyFrame.mine) {
        unawaited(_renderLostKeyPhoto(relPath, motionUrl, keyFrame));
      }
    } catch (_) {
      if (mounted) setState(() => _metadataLoading = false);
    }
  }

  /// Where the motion of the photo at [relPath] streams from: the clip beside
  /// it, or the one in the file when it plays here. Null for a photo with no
  /// motion to play.
  Uri? _motionUrlOf(PhotoMetadata meta, String relPath) {
    final sidecar = meta.livePhotoVideoPath;
    final embedded = meta.motionVideo;
    if (sidecar != null) {
      return FilesService.constructMediaUrl(sidecar, serial: _currentSerial);
    }
    if (embedded != null && embedded.playable) {
      return FilesService.constructMotionVideoUrl(
        relPath,
        serial: _currentSerial,
      );
    }
    return null;
  }

  /// Renders again, without a word, the key photo this account chose whose
  /// frame the Quark lost, as after a restore from a backup (#4159).
  Future<void> _renderLostKeyPhoto(
    String relPath,
    Uri motionUrl,
    PhotoKeyFrame keyFrame,
  ) async {
    final serial = _currentSerial;
    try {
      final saved = await renderAndSaveKeyFrame(
        relPath: relPath,
        serial: serial,
        motionUrl: motionUrl,
        offset: keyFrame.offset,
      );
      if (saved == null || !mounted) return;
      _listChanged = true;
      if (relPath == _currentRelPath && serial == _currentSerial) {
        await _loadMetadataForCurrent();
      }
    } catch (_) {
      // The camera's still shows until the next time the photo opens.
    }
  }

  /// The key photo to draw over the still (#4159), or null for the still:
  /// the preview tier, which the Quark cuts from the chosen frame, named by
  /// a version that changes with the choice.
  ImageProvider? get _keyPhotoImage {
    final relPath = _currentRelPath;
    final metadata = _metadata;
    final keyFrame = metadata?.keyFrame;
    if (relPath == null || keyFrame == null || keyFrame.needsImage) {
      return null;
    }
    final url = FilesService.constructThumbnailUrl(
      relPath,
      serial: _currentSerial,
      size: 'preview',
      version: thumbnailVersion(
        metadata!.mtime.millisecondsSinceEpoch ~/ 1000,
        metadata.rotationQuarters,
        keyFrame: keyFrame.version,
      ),
    );
    return ThumbnailCacheManager.fullImage(url);
  }

  /// Opens the key photo picker on the Live Photo showing (#4159). A new
  /// choice shows in place of the still, with Undo to put the old one back.
  Future<void> _chooseKeyPhoto() async {
    final relPath = _currentRelPath;
    final metadata = _metadata;
    final motionUrl = metadata == null || relPath == null
        ? null
        : _motionUrlOf(metadata, relPath);
    if (relPath == null || metadata == null || motionUrl == null) return;
    final serial = _currentSerial;
    final previous = metadata.keyFrame;
    final outcome = await Navigator.of(context).push<KeyPhotoOutcome>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => KeyPhotoPage(
          relPath: relPath,
          serial: serial,
          motionUrl: motionUrl,
          still: MemoryImage(_currentBytes!),
          rotationQuarters: _rotationQuarters,
          current: previous,
        ),
      ),
    );
    if (outcome == null || !mounted) return;
    await _showKeyPhotoChanged(relPath, serial);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            outcome.keyFrame == null
                ? 'Key photo reset.'
                : 'Key photo updated.',
          ),
          action: SnackBarAction(
            key: const ValueKey('live_key_photo_undo'),
            label: 'Undo',
            onPressed: () =>
                _undoKeyPhoto(relPath, serial, motionUrl, previous),
          ),
        ),
      );
  }

  /// Puts back the key photo [previous], or the camera's still when null.
  Future<void> _undoKeyPhoto(
    String relPath,
    String? serial,
    Uri motionUrl,
    PhotoKeyFrame? previous,
  ) async {
    try {
      if (previous == null) {
        await FilesService.resetPhotoKeyFrame(relPath, serial: serial);
      } else {
        await renderAndSaveKeyFrame(
          relPath: relPath,
          serial: serial,
          motionUrl: motionUrl,
          offset: previous.offset,
        );
      }
      await _showKeyPhotoChanged(relPath, serial);
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'undo the change'));
    }
  }

  /// Shows the photo at [relPath] with its new key photo: the thumbnails
  /// kept under the old choice go, and its metadata, which names the new
  /// one, is fetched again.
  Future<void> _showKeyPhotoChanged(String relPath, String? serial) async {
    _listChanged = true;
    if (relPath != _currentRelPath || serial != _currentSerial) return;
    await _evictCachedPhoto(_rotationQuarters);
    await _loadMetadataForCurrent();
  }

  void _onLiveChanged() {
    if (mounted) setState(() {});
  }

  void _toggleLiveMute() {
    setState(() => _liveVideoMuted = !_liveVideoMuted);
    _live.setMuted(_liveVideoMuted);
  }

  bool get _isDesktop =>
      MediaQuery.sizeOf(context).width >= QuarkAppBar.compactBreakpoint &&
      QuarkDisplayFeatures.horizontalHingeOf(context) == null;

  bool get _isCurrentHeic => heicImageExtensions.contains(
    fileExtension(_currentRelPath ?? _currentName),
  );

  /// Whether the photo on screen is HDR and this screen can show it so. A
  /// HEIC is shown from its stored JPEG preview, which has no gain map, so
  /// only platforms that decode the original HEIC in [HdrPhotoLayer] show it
  /// in HDR (#4502).
  bool get _canShowHdr =>
      (_metadata?.hdr ?? false) &&
      (!_isCurrentHeic || widget.supportsHdrHeic()) &&
      widget.screenShowsHdr();

  /// Loads whichever original bytes carry the HDR gain map for the photo on
  /// screen: the unconverted HEIC into [_hdrOriginalBytes] without replacing
  /// the JPEG preview, or the original file via [_loadOriginal].
  Future<void> _loadHdrSource() =>
      _isCurrentHeic ? _loadHdrOriginal() : _loadOriginal();

  /// Downloads the original HEIC bytes for [HdrPhotoLayer] without touching
  /// [_currentBytes], which stays the JPEG preview Flutter renders (#4502).
  Future<void> _loadHdrOriginal() {
    final relPath = _currentRelPath;
    if (!_isCurrentHeic || _hdrOriginalBytes != null || relPath == null) {
      return Future.value();
    }
    if (_loadingHdrOriginal != null) return _loadingHdrOriginal!;
    final serial = _currentSerial;
    late final Future<void> request;
    request = () async {
      try {
        final bytes = await widget.loadHdrOriginal(relPath, serial: serial);
        if (!mounted || bytes == null) return;
        if (relPath != _currentRelPath || serial != _currentSerial) return;
        setState(() => _hdrOriginalBytes = bytes);
      } catch (e) {
        debugPrint('ImageViewerPage: failed to load the HDR original: $e');
      } finally {
        if (_loadingHdrOriginal == request) _loadingHdrOriginal = null;
      }
    }();
    return _loadingHdrOriginal = request;
  }

  /// Switches HDR photos between HDR and SDR, fetching the original that
  /// carries the gain map when it is not on screen yet.
  void _toggleHdr() {
    setState(() => _hdrOn = !_hdrOn);
    if (_hdrOn) unawaited(_loadHdrSource());
  }

  /// Shows or hides the photo's details: the sidebar on a desktop, the
  /// drawer on a phone.
  void _toggleInfo() => _setInfoOpen(!_infoOpen);

  void _closeInfo() => _setInfoOpen(false);

  /// A tap on the photo, on a phone: closes the info when it is open, and
  /// otherwise hides or shows the bars. With a screen reader on, the bars
  /// stay: hidden, their buttons could not be found.
  void _onPhotoTap() {
    if (_infoOpen) {
      _closeInfo();
    } else if (_barsHidden || !MediaQuery.accessibleNavigationOf(context)) {
      setState(() => _barsHidden = !_barsHidden);
    }
  }

  void _setInfoOpen(bool open) {
    _infoToggled = true;
    setState(() {
      _infoOpen = open;
      // The Info button closes the drawer, so it has to be there.
      if (open) _barsHidden = false;
    });
    if (_isDesktop && EmbeddedFilePaneScope.maybeOfUnwatched(context) == null) {
      _prefs?.setBool(_kSidebarOpenKey, open);
    }
  }

  void _setSidebarWidth(double width) {
    setState(() => _sidebarWidth = width);
    _prefs?.setDouble(_kSidebarWidthKey, width);
  }

  Future<void> _toggleFavorite() async {
    if (!_isQuarkPhoto) return;
    final relPath = _currentRelPath!;
    final serial = _currentSerial;

    // Optimistic update.
    setState(() => _isFavorite = !_isFavorite);

    try {
      final nowFav = await FavoritesService.toggle(
        relPath: relPath,
        serial: serial?.isNotEmpty == true ? serial : null,
      );
      if (!mounted) return;
      // Reconcile with server truth in case of any race, and flag the list
      // as changed so the caller refreshes (e.g. removes from Favorites tab).
      setState(() => _isFavorite = nowFav);
      _listChanged = true;
      _loadMetadata(); // the Favorites album joins or leaves the sidebar
    } catch (e) {
      if (!mounted) return;
      // Roll back and surface the error.
      setState(() => _isFavorite = !_isFavorite);
      showMessage(context, Errors.message(e, 'update the favorite'));
    }
  }

  /// Turns the photo through [_rotationValue], or lands it at the end at once
  /// under reduced motion (#2607).
  void _playRotation() =>
      _rotationAnim.forward(from: reduceMotionOf(context) ? 1 : 0);

  Future<void> _rotate() async {
    if (_currentVideo != null) return;
    if (!_isQuarkPhoto) {
      showMessage(context, 'Rotation is only supported for Quark photos');
      return;
    }

    final oldQuarters = _rotationQuarters;
    final oldAngle = oldQuarters * math.pi / 2;
    final newQuarters = (oldQuarters + 1) % 4;
    final newAngle =
        newQuarters * math.pi / 2 +
        (newQuarters == 0 ? math.pi * 2 : 0); // always animate forward

    // Optimistically apply the rotation in the UI.
    setState(() {
      _rotationQuarters = newQuarters;
      _setMotionLook(false);
    });
    _rotationValue = Tween<double>(
      begin: oldAngle,
      end: newAngle,
    ).animate(CurvedAnimation(parent: _rotationAnim, curve: Curves.easeOut));
    _playRotation();

    try {
      await FilesService.rotatePhoto(
        _currentRelPath!,
        serial: _currentSerial,
        rotationQuarters: newQuarters,
      );
      await _evictCachedPhoto(oldQuarters);
      _listChanged = true;
    } catch (e) {
      // Roll back the visual rotation and inform the user.
      if (!mounted) return;
      setState(() {
        _rotationQuarters = oldQuarters;
        _rotationValue = Tween<double>(begin: newAngle, end: oldAngle).animate(
          CurvedAnimation(parent: _rotationAnim, curve: Curves.easeOut),
        );
      });
      _playRotation();
      showMessage(context, Errors.message(e, 'rotate the photo'));
    }
  }

  /// Forgets what this device kept of the photo on screen, after its content
  /// or rotation changed on the Quark: the thumbnail, on disk and decoded, in
  /// both sizes the app draws — the list's `sm` and the grids' default — so
  /// the next load fetches the new one instead of showing the stale one
  /// first. The photos grid names the version in `v`, and the change moved it
  /// to a new URL the grid picks up when it refreshes; its old entry, cached
  /// as immutable under [quarters], goes too (#4217). The full-resolution
  /// bytes go for the same reason: their cache is keyed by path and serial,
  /// neither of which changed (#1710).
  Future<void> _evictCachedPhoto(int quarters) async {
    final relPath = _currentRelPath!;
    final serial = _currentSerial;
    final mtime = _metadata?.mtime;
    final oldVersion = mtime == null
        ? null
        : thumbnailVersion(
            mtime.millisecondsSinceEpoch ~/ 1000,
            quarters,
            keyFrame: _metadata?.keyFrame?.version,
            rawDevelop: _metadata?.rawDevelopVersion,
          );
    for (final (size, version) in [
      (null, null),
      ('sm', null),
      if (oldVersion != null) (null, oldVersion),
    ]) {
      await ThumbnailCacheManager.evict(
        FilesService.constructThumbnailUrl(
          relPath,
          serial: serial,
          size: size,
          version: version,
        ),
      );
    }
    PhotoBytesCache.instance.evict(PhotoBytesCache.key(relPath, serial));
  }

  /// Saves the file the photo held before an edit was saved over it (#4163),
  /// under the photo's own name.
  Future<void> _downloadOriginal() async {
    final originalPath = _metadata?.originalPath;
    if (originalPath == null) return;
    await downloadViewedFile(
      context,
      path: originalPath,
      serial: _currentSerial,
      name: _currentName,
    );
  }

  /// Puts the photo back to its original, once the user confirms (#4163),
  /// and shows it. The photo keeps its albums and favorite.
  Future<void> _revertToOriginal() async {
    final relPath = _currentRelPath;
    if (relPath == null) return;
    final serial = _currentSerial;
    final confirmed = await confirmAction(
      context,
      title: 'Revert to original?',
      message:
          'This removes the edits to "$_currentName" and puts the photo '
          'back the way it was first saved. It stays in its albums.',
      confirmLabel: 'Revert',
      keyPrefix: 'photo_revert',
    );
    if (confirmed != true || !mounted) return;
    try {
      await FilesService.revertPhotoEdit(relPath, serial: serial);
      await _showRewritten(relPath, serial, 'Reverted to the original');
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'revert the photo'));
    }
  }

  /// Copies the adjustments the last adjust save over the photo rendered
  /// with (#4656), for Paste edits in another photo's editor or onto a
  /// selection.
  void _copyEdits() {
    final adjustments = _metadata?.editAdjustments;
    if (adjustments == null) return;
    PhotoEditClipboard.instance.copy(adjustments);
    showMessage(context, PhotoEditClipboard.copiedMessage);
  }

  /// Whether the photo showing is a camera RAW file, which adds the Develop
  /// tab to its editor (#4208).
  bool get _currentIsRaw {
    final relPath = _currentRelPath;
    return relPath != null &&
        rawImageExtensions.contains(fileExtension(relPath));
  }

  /// Opens the editor on the photo showing (#5492), its tools as tabs. The
  /// editor pops with the path it saved to: a save over the photo shows the
  /// edited photo in its place; a copy says where it went.
  Future<void> _edit() async {
    final relPath = _currentRelPath;
    if (relPath == null) return;
    final serial = _currentSerial;
    final saved = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => PhotoEditPage(
          relPath: relPath,
          serial: serial,
          tools: PhotoEditTool.forPhoto(isRaw: _currentIsRaw),
          initialLensProfile: _metadata?.lensProfile,
        ),
      ),
    );
    if (saved == null || !mounted) return;
    _listChanged = true;
    if (_samePath(saved, relPath)) {
      try {
        await _showRewritten(relPath, serial, 'Saved');
      } catch (e) {
        if (mounted) showMessage(context, Errors.message(e, 'load the photo'));
      }
      return;
    }
    showMessage(context, 'Saved as a copy: ${saved.split('/').last}');
  }

  static bool _samePath(String a, String b) =>
      a.replaceFirst(RegExp('^/+'), '') == b.replaceFirst(RegExp('^/+'), '');

  /// Shows the photo at [relPath] again after the Quark rewrote it, a
  /// revert or a saved edit, and says [message]: its cached copies and
  /// preview go, and its bytes and metadata are fetched anew.
  Future<void> _showRewritten(
    String relPath,
    String? serial,
    String message,
  ) async {
    await _evictCachedPhoto(_rotationQuarters);
    // A rotation leaves the preview's pixels alone; a rewrite does not.
    await PhotoDiskCache.evict(relPath, serial: serial);
    _listChanged = true;
    final bytes = await FilesService.downloadFileBytes(relPath, serial: serial);
    if (!mounted) return;
    showMessage(context, message);
    // The user may have stepped to another photo while it loaded.
    if (relPath != _currentRelPath || serial != _currentSerial) return;
    if (bytes != null) {
      setState(() {
        _currentBytes = bytes;
        _showingOriginal = true;
        _hdrOriginalBytes = null;
        _loadingHdrOriginal = null;
      });
    }
    await _loadMetadataForCurrent();
  }

  /// Saves the photo showing in the format chosen in Settings, or with
  /// [otherFormat] the other one (#4188), losing what [strip] names, by
  /// default what Settings removes (#4496).
  Future<void> _download({
    bool otherFormat = false,
    DownloadStrip? strip,
  }) async {
    final relPath = _currentRelPath;
    if (relPath == null) return;
    await downloadViewedPhoto(
      context,
      path: relPath,
      serial: _currentSerial,
      name: _currentName,
      otherFormat: otherFormat,
      strip: strip,
    );
  }

  /// Puts the photo showing, and a Live Photo's video with it, into the
  /// phone's photo library (#4167).
  Future<void> _saveToPhone() async {
    final relPath = _currentRelPath;
    if (relPath == null) return;
    final item = SaveToPhoneItem(serial: _currentSerial ?? '', path: relPath);
    await SaveToPhoneDialog.show(
      context,
      title: 'Save to phone',
      items: () async => [item],
    );
  }

  /// Exports the photo showing as a new file of a chosen size, format,
  /// quality and metadata (#4209). The photo itself is not touched.
  Future<void> _export() async {
    final relPath = _currentRelPath;
    if (relPath == null) return;
    final exported = await exportPhotosWithSheet(context, [
      (serial: _currentSerial ?? '', relPath: relPath),
    ]);
    // A new file beside the photo belongs in the grid the viewer returns to.
    if (exported) _listChanged = true;
  }

  Future<void> _addToAlbum() async {
    final relPath = _currentRelPath;
    if (relPath == null) return;
    final album = await AlbumPickerSheetHost.show(
      context,
      selectedCount: 1,
      loadAlbums: () async =>
          (await AlbumService.listAlbums(tree: true)).toUserAlbumItems(),
    );
    if (album == null || !mounted) return;
    try {
      await AlbumService.addPhotoToAlbum(
        album.id,
        deviceSerial: _currentSerial ?? '',
        relPath: relPath,
      );
      if (!mounted) return;
      _listChanged = true;
      showMessage(context, 'Added to ${album.name}');
      _loadMetadata(); // refresh album list in sidebar
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'add it to the album'));
      }
    }
  }

  Future<void> _removeFromAlbum(PhotoAlbum album) async {
    final relPath = _currentRelPath;
    if (relPath == null) return;
    try {
      await AlbumService.removePhotoFromAlbum(
        album.id,
        deviceSerial: _currentSerial ?? '',
        relPath: relPath,
      );
      if (!mounted) return;
      _listChanged = true;
      showMessage(context, 'Removed from ${album.name}');
      _loadMetadata();
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'remove it from the album'));
      }
    }
  }

  /// Opens the album in place on the Photos page (#1916). Only the id is known
  /// here; the page rewrites the URL to the album's name once it resolves.
  void _navigateToAlbum(AlbumRef ref) =>
      context.go(AppRoutes.photosAlbum('${ref.id}'));

  /// Opens the share sheet for the photo showing (#1911).
  Future<void> _share() async {
    final relPath = _currentRelPath;
    if (relPath == null) return;
    await showShareSheet(
      context,
      deviceSerial: _currentSerial ?? '',
      relPath: relPath,
      name: _currentName,
    );
  }

  /// Copies the photo showing to the system clipboard (#3436).
  Future<void> _copyToClipboard() async {
    final relPath = _currentRelPath;
    if (relPath == null) return;
    final bytes = _currentBytes;
    final load = widget.loadOriginal;
    final serial = _currentSerial;
    await copyPhotoToClipboard(
      context,
      // A preview is a smaller copy: the clipboard gets the photo itself.
      () async => _showingOriginal || load == null
          ? bytes
          : await load(relPath, serial: serial),
    );
  }

  Future<void> _duplicate() async {
    final relPath = _currentRelPath;
    if (relPath == null) return;
    try {
      final newRelPath = await FilesService.copyPhoto(
        relPath,
        serial: _currentSerial,
      );
      if (!mounted) return;
      final newName = newRelPath.contains('/')
          ? newRelPath.substring(newRelPath.lastIndexOf('/') + 1)
          : newRelPath;
      _listChanged = true;
      showMessage(context, 'Copy saved as $newName');
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'copy the photo'));
    }
  }

  /// Copies the photo's paired clip, or the video embedded in a motion photo
  /// (#4520), into a folder the person picks on the photo's drive (#3571).
  /// The photo and the clip stay as they are.
  Future<void> _exportClip() async {
    final relPath = _currentRelPath;
    if (relPath == null) return;
    final serial = _currentSerial?.trim() ?? '';
    final settings = AppSettings.instance;
    final folder = await ExportFolderDialog.show(
      context,
      driveName: serial.isEmpty ? 'your Quark' : 'this drive',
      rootPath: serial.isEmpty
          ? landingPath(
              isAdmin: settings.isAdmin.value,
              username: settings.username,
            )
          : '',
      listFiles: (path) =>
          const FileBrowserController().fetchDeviceFiles(path, serial),
    );
    if (folder == null || !mounted) return;
    try {
      final saved = await FilesService.exportPhotoClip(
        relPath,
        destDir: folder,
        serial: serial,
      );
      if (!mounted) return;
      showMessage(context, 'Clip saved as ${saved.split('/').last}');
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'export the clip'));
    }
  }

  Future<void> _confirmDelete() async {
    final relPath = _currentRelPath;
    if (relPath == null) return;
    // Shares the Files confirmation rather than wording its own. This one used
    // to promise a permanent delete that "cannot be undone", which stopped
    // being true when every delete started going to the trash (#1844, #2049) —
    // and the two dialogs delete through the same endpoint.
    final confirmed = await confirmDelete(context, '"$_currentName"');
    if (confirmed != true || !mounted) return;
    try {
      final dir = relPath.contains('/')
          ? relPath.substring(0, relPath.lastIndexOf('/'))
          : '';
      await FilesService.deleteFile(
        dir,
        _currentName,
        deviceSerial: _currentSerial,
      );
      if (!mounted) return;
      _listChanged = true;
      _close();
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'delete the photo'));
      }
    }
  }

  /// Adds [mark] to the photo on screen, after the rules are shown and
  /// confirmed, or takes it off when [marked] is false (#4487). The photo
  /// leaves the list this viewer was opened from either way, so the viewer
  /// closes. A photo made private is first forgotten by every cache on this
  /// device.
  Future<void> _setMark(PhotoMark mark, {required bool marked}) async {
    final relPath = _currentRelPath;
    if (relPath == null) return;
    final serial = _currentSerial ?? '';
    if (marked && !await confirmPhotoMark(context, mark, count: 1)) return;
    final metadata = _metadata;
    try {
      await PhotoVisibilityService.mark(
        mark,
        marked: marked,
        photos: [(serial: serial, relPath: relPath)],
      );
      if (mark == PhotoMark.private && marked) {
        await purgeCachedPhotos([
          (
            serial: serial,
            relPath: relPath,
            version: metadata == null
                ? null
                : thumbnailVersion(
                    metadata.mtime.millisecondsSinceEpoch ~/ 1000,
                    metadata.rotationQuarters,
                    keyFrame: metadata.keyFrame?.version,
                    rawDevelop: metadata.rawDevelopVersion,
                  ),
          ),
        ]);
      }
      if (!mounted) return;
      _listChanged = true;
      showMessage(context, PhotoMarkCopy.done(mark, marked: marked));
      _close();
    } catch (e) {
      if (!mounted) return;
      showMessage(
        context,
        Errors.photoMark(
          e,
          marked
              ? PhotoMarkCopy.addAction(mark, 'the photo')
              : PhotoMarkCopy.removeAction(mark, 'the photo'),
        ),
      );
    }
  }

  /// Moves the photo on screen into the shared library when [add], or back
  /// out (#4181). It has another path after that, so the viewer closes.
  Future<void> _moveToShared({required bool add}) async {
    final relPath = _currentRelPath;
    if (relPath == null) return;
    try {
      await widget.moveToShared!((
        serial: _currentSerial ?? '',
        relPath: relPath,
      ), add: add);
      if (!mounted) return;
      _listChanged = true;
      showMessage(context, SharedLibraryCopy.done(add: add));
      _close();
    } catch (e) {
      if (!mounted) return;
      showMessage(
        context,
        Errors.message(e, SharedLibraryCopy.action('the photo', add: add)),
      );
    }
  }

  void _close() {
    final onClose = widget.onClose;
    if (onClose != null) {
      onClose();
      return;
    }
    final embedded = EmbeddedFilePaneScope.maybeOfUnwatched(context);
    if (embedded != null) {
      embedded.onCloseViewer?.call();
      return;
    }
    Navigator.of(context).pop(_listChanged);
  }

  KeyEventResult _handleKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // Keys typed into a field, the caption's (#4176), are text, not
    // shortcuts: F would star the photo and the letter never arrive.
    final typing = FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<EditableText>();
    if (typing != null) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (event.logicalKey == LogicalKeyboardKey.keyC &&
        (keyboard.isControlPressed || keyboard.isMetaPressed)) {
      _copyToClipboard();
      return KeyEventResult.handled;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowLeft:
        _goToPage(-1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowRight:
        _goToPage(1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.escape:
        if (EmbeddedFilePaneScope.maybeOfUnwatched(context) != null) {
          return KeyEventResult.ignored;
        }
        _close();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.keyI:
        _toggleInfo();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.keyF:
        _toggleFavorite();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.keyR:
        _rotate();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.question:
        _showShortcutsDialog(context);
        return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final embedded = EmbeddedFilePaneScope.maybeOf(context);
    final isDesktop = embedded != null || _isDesktop;
    final metadata = _metadata;
    // The bytes on screen are the file itself only once they are the original.
    final fileSize = _showingOriginal ? _currentBytes?.length : null;
    final isLive = metadata?.isLivePhoto ?? false;
    final isEdited = metadata?.isEdited ?? false;
    final bytes = _currentBytes;
    final loadError = _loadError;
    final canShowHdr = _canShowHdr;
    // A photo turned on its side is not the panorama its file describes, so
    // it opens flat.
    final projection = _rotationQuarters == 0 ? metadata?.projection : null;
    final lookingAround = projection != null && !_viewFlat;
    final lookDeltas = lookingAround && _motionLook && _gyroAvailable
        ? _lookDeltas
        : null;
    // Only an account that can write to the photo changes where it was
    // taken (#4175).
    final canEditLocation =
        _tagTarget != null && (metadata?.canEditLocation ?? false);
    // One menu for the bar's `more_vert` and a right-click on the photo.
    final locationDownload = flippedLocationDownload(_currentName);
    // Every account's tags on a Quark photo, the account's own to edit
    // (#3567). A photo with no Quark path has none.
    final photoTagError = _tags.photoError;
    final tags = _tagTarget == null
        ? null
        : PhotoTagsSection(
            tags: _tags.photoTagItems,
            error: photoTagError == null
                ? null
                : Errors.photoTag(photoTagError, "load the photo's tags"),
            onEdit: _editTags,
          );
    // The photo's caption (#4176): a field for an account that may change
    // the photo, the caption alone for one that may not, nothing for a photo
    // with neither.
    final captionTarget = '${_currentSerial ?? ''}:$_currentRelPath';
    if (_captionTarget != captionTarget) {
      _captionTarget = captionTarget;
      _captionKey = GlobalKey();
    }
    final caption =
        metadata == null ||
            _tagTarget == null ||
            !PhotoCaptionSection.shows(
              caption: metadata.caption,
              embeddedCaption: metadata.embeddedCaption,
              canEdit: metadata.canEditCaption,
            )
        ? null
        : PhotoCaptionSection(
            key: _captionKey,
            caption: metadata.caption,
            embeddedCaption: metadata.embeddedCaption,
            canEdit: metadata.canEditCaption,
            saving: _captionSaving,
            error: _captionError == null
                ? null
                : Errors.message(_captionError, 'save the caption'),
            onSave: _saveCaption,
          );
    // Only someone who can write to the photo's folder may correct its date;
    // a reader sees it with no edit (#4174).
    final editDate =
        _isQuarkPhoto && (metadata?.canEditDate ?? false) && !_dates.busy
        ? _editDate
        : null;
    final video = _currentVideo;
    final inSharedLibrary = widget.sharedLibrary.contains(
      _currentSerial ?? '',
      _currentRelPath ?? '',
    );
    final canEdit = _isQuarkPhoto && _currentVideo == null;
    final moreMenu = ImageViewerMoreMenu(
      includeBarActions: !isDesktop,
      relPath: _currentRelPath,
      sourceAlbum: widget.sourceAlbum,
      onRotate: _rotate,
      onDownload: _download,
      onAddToAlbum: _addToAlbum,
      onRemoveFromAlbum: () => _removeFromAlbum(widget.sourceAlbum!),
      onCopy: _copyToClipboard,
      copyUnavailableReason: imageClipboardUnavailableReason,
      onDuplicate: _duplicate,
      onShare: _share,
      onDelete: _confirmDelete,
      otherFormatDownload: offersJpegDownload(_currentName)
          ? (
              label: otherFormatDownloadLabel(_currentName),
              onSelected: () => _download(otherFormat: true),
            )
          : null,
      locationDownload: locationDownload == null
          ? null
          : (
              label: locationDownload.label,
              onSelected: () => _download(strip: locationDownload.strip),
            ),
      onExport: _currentRelPath == null || _currentVideo != null
          ? null
          : _export,
      onDownloadOriginal: isEdited ? _downloadOriginal : null,
      onRevertToOriginal: isEdited ? _revertToOriginal : null,
      onExportClip: (metadata?.canExportClip ?? false) ? _exportClip : null,
      onChooseKeyPhoto: isLive && video == null ? _chooseKeyPhoto : null,
      keyPhotoUnavailable:
          !canReadVideoFrames ||
          bytes == null ||
          _live.status != LiveMotionStatus.ready,
      onCopyEdits: metadata?.editAdjustments == null ? null : _copyEdits,
      onSlideshow: widget.onSlideshow == null
          ? null
          : () => widget.onSlideshow!(_currentIndex),
      onSaveToPhone: SaveToPhoneController.isAvailable ? _saveToPhone : null,
      onSaveToDevice: widget.onSaveToDevice,
      onSaveToFiles: widget.onSaveToFiles,
      // The marks are the account's own, read from the metadata; until it
      // has loaded the entries wait rather than guess (#4487).
      archived: metadata?.archived ?? false,
      isPrivate: metadata?.isPrivate ?? false,
      onToggleArchived: metadata == null
          ? null
          : () => _setMark(PhotoMark.archived, marked: !metadata.archived),
      onTogglePrivate: metadata == null
          ? null
          : () => _setMark(PhotoMark.private, marked: !metadata.isPrivate),
      inSharedLibrary: inSharedLibrary,
      onToggleSharedLibrary:
          widget.moveToShared == null || !widget.sharedLibrary.enabled
          ? null
          : () => _moveToShared(add: !inSharedLibrary),
    );
    // Neither swipe nor pull while a drag means something else: panning a
    // zoomed photo, or looking around in a panorama.
    final swipes = embedded == null && !_zoomedIn && !lookingAround;
    final photoArea = PhotoArea(
      key: _photoAreaKey,
      currentPhoto: video != null
          ? VideoPageCard(
              name: video.name,
              onPlay: () => widget.playVideo(context, video.url, video.name),
            )
          : bytes != null && lookingAround
          ? ProjectedPhoto(
              bytes: bytes,
              projection: projection,
              name: _currentName,
              lookDeltas: lookDeltas,
            )
          : bytes != null
          ? CurrentPhoto(
              bytes: bytes,
              hdrBytes: _isCurrentHeic ? _hdrOriginalBytes : null,
              rotation: _rotationValue,
              zoomController: _zoomController,
              zoomedIn: _zoomedIn,
              live: _live,
              keyPhoto: _keyPhotoImage,
              showHdr:
                  canShowHdr &&
                  _hdrOn &&
                  (_isCurrentHeic
                      ? _hdrOriginalBytes != null
                      : _showingOriginal),
            )
          : Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (loadError == null) const QuarkLoader(),
                  const SizedBox(height: 16),
                  Text(
                    loadError ?? _currentName,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70),
                  ),
                ],
              ),
            ),
      neighborPhoto: (index) => switch (_neighborBytes[index]) {
        final bytes? => NeighborPhoto(bytes: bytes),
        null => null,
      },
      pageController: _pageController,
      currentIndex: _currentIndex,
      imageCount: _pageCount,
      onPageChanged: _onPageChanged,
      // Looking around takes every drag, as zooming in does.
      zoomedIn: _zoomedIn || lookingAround,
      loading: _loading,
      isLive: isLive,
      liveVideoReady: _live.status == LiveMotionStatus.ready,
      liveUnavailableMessage:
          _liveVideoError ??
          (_live.status == LiveMotionStatus.unplayable
              ? liveMotionUnavailableMessage
              : null),
      liveVideoError: _liveVideoError,
      liveVideoPlaying: _live.playing,
      liveVideoMuted: _liveVideoMuted,
      onStartLivePlayback: _live.play,
      onStopLivePlayback: _live.stop,
      onToggleLiveMute: _toggleLiveMute,
      isHdr: metadata?.hdr ?? false,
      hdrOn: canShowHdr && _hdrOn,
      onToggleHdr: canShowHdr ? _toggleHdr : null,
      onTap: isDesktop ? null : _onPhotoTap,
      onDismissInfo: swipes && !isDesktop && _infoOpen ? _closeInfo : null,
      onSwipeUp: swipes && !_infoOpen ? _toggleInfo : null,
      onSwipeDown: swipes ? _close : null,
      pull: _pull,
      panoramaKind: projection == null
          ? null
          : projection.isSphere
          ? PanoramaKind.sphere
          : PanoramaKind.panorama,
      viewFlat: _viewFlat,
      onViewFlatChanged: (flat) => setState(() {
        _viewFlat = flat;
        if (flat) _setMotionLook(false);
      }),
      motionLook: _motionLook,
      onMotionLookChanged: _gyroAvailable
          ? (on) => setState(() => _setMotionLook(on))
          : null,
    );
    // The photo is the one item on screen, so a right-click anywhere on it
    // opens its menu, at the pointer (#2276).
    final clickablePhoto = GestureDetector(
      key: const ValueKey('image_viewer_photo'),
      onSecondaryTapUp: moreMenu.isEmpty
          ? null
          : (details) => moreMenu.showAt(context, details.globalPosition),
      child: photoArea,
    );
    final desktopBody = DesktopBody(
      photoArea: clickablePhoto,
      sidebarOpen: _infoOpen,
      sidebarWidth: _sidebarWidth,
      onSidebarWidthChanged: _setSidebarWidth,
      onSidebarOpenChanged: _setInfoOpen,
      name: _currentName,
      fileSize: fileSize,
      metadata: metadata,
      loading: _metadataLoading,
      onAlbumTap: _navigateToAlbum,
      caption: caption,
      tags: tags,
      onEditLocation: canEditLocation ? _editLocation : null,
      onEditDate: editDate,
    );
    if (embedded != null) {
      final showNav = _pageCount > 1;
      return Focus(
        key: const ValueKey('image_viewer_focus'),
        focusNode: _focusNode,
        autofocus: false,
        onKeyEvent: _handleKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            EmbeddedFileViewerHeader(
              title: _currentName,
              fileNameForIcon: _currentName,
              hasDownloadAction: _currentRelPath != null,
              actions: [
                if (showNav) ...[
                  QuarkBarIconButton(
                    key: const ValueKey('image_viewer_previous'),
                    icon: QuarkIcons.chevron_left,
                    tooltip: 'Previous (←)',
                    onPressed: _hasPrev ? () => _goToPage(-1) : null,
                  ),
                  QuarkBarIconButton(
                    key: const ValueKey('image_viewer_next'),
                    icon: QuarkIcons.chevron_right,
                    tooltip: 'Next (→)',
                    onPressed: _hasNext ? () => _goToPage(1) : null,
                  ),
                ],
                QuarkBarIconButton(
                  key: const ValueKey('image_viewer_favorite'),
                  icon: _isFavorite ? QuarkIcons.star : QuarkIcons.star_border,
                  tooltip: 'Favorite (F)',
                  onPressed: _toggleFavorite,
                ),
                QuarkBarIconButton(
                  key: const ValueKey('image_viewer_rotate'),
                  icon: QuarkIcons.rotate_90_degrees_cw_outlined,
                  tooltip: 'Rotate 90° CW (R)',
                  onPressed: _rotate,
                ),
                if (_currentRelPath != null)
                  QuarkBarIconButton(
                    key: const ValueKey('image_viewer_download'),
                    icon: QuarkIcons.download_outlined,
                    tooltip: 'Download',
                    onPressed: _download,
                  ),
                QuarkBarIconButton(
                  key: const ValueKey('image_viewer_info'),
                  icon: _infoOpen ? QuarkIcons.info : QuarkIcons.info_outline,
                  tooltip: 'Info (I)',
                  onPressed: _toggleInfo,
                ),
                if (!moreMenu.isEmpty)
                  Builder(
                    builder: (context) => QuarkBarIconButton(
                      key: const ValueKey('image_viewer_more'),
                      icon: QuarkIcons.more_vert,
                      tooltip: 'More options',
                      onPressed: () =>
                          moreMenu.showAt(context, quarkMenuAnchor(context)),
                    ),
                  ),
                QuarkBarIconButton(
                  key: const ValueKey('image_viewer_shortcuts'),
                  icon: QuarkIcons.keyboard_outlined,
                  tooltip: 'Keyboard shortcuts (?)',
                  onPressed: () => _showShortcutsDialog(context),
                ),
              ],
            ),
            Expanded(
              child: ColoredBox(color: Colors.black, child: desktopBody),
            ),
          ],
        ),
      );
    }

    // A phone turned wide has no way to bring the bars back, so it shows them.
    final barsHidden = _barsHidden && !isDesktop;
    final hasHorizontalHinge =
        QuarkDisplayFeatures.horizontalHingeOf(context) != null;
    final actionBar = isDesktop
        ? null
        : ViewerChrome(
            hidden: barsHidden,
            pull: _pull,
            child: PhotoViewerActionBar(
              isFavorite: _isFavorite,
              infoOpen: _infoOpen,
              onShare: _isQuarkPhoto ? _share : null,
              onFavorite: _isQuarkPhoto ? _toggleFavorite : null,
              onEdit: canEdit ? _edit : null,
              onInfo: _toggleInfo,
              onDelete: _isQuarkPhoto ? _confirmDelete : null,
            ),
          );

    // `canPop: false` reports `RoutePopDisposition.doNotPop`, which is what
    // turns off the iOS left-edge back-swipe on this route. Without it that
    // edge gesture beats the photo page view near the bezel and drops the
    // user out of the viewer mid-swipe (#1707). Every other exit calls
    // `_close` directly, which never consults this scope, so only a system
    // back arrives here and it is closed by hand.
    return PopScope<bool>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _close();
      },
      child: Focus(
        key: const ValueKey('image_viewer_focus'),
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _handleKey,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ViewerBackdrop(pull: _pull),
            Scaffold(
              backgroundColor: Colors.transparent,
              appBar: ViewerChrome(
                hidden: barsHidden,
                pull: _pull,
                child: ImageViewerAppBar(
                  isDesktop: isDesktop,
                  name: _currentName,
                  date: (metadata?.exif?.dateTaken ?? metadata?.mtime)
                      ?.toLocal(),
                  currentIndex: _currentIndex,
                  imageCount: _pageCount,
                  hasPrev: _hasPrev,
                  hasNext: _hasNext,
                  onPrevious: () => _goToPage(-1),
                  onNext: () => _goToPage(1),
                  isFavorite: _isFavorite,
                  sidebarOpen: _infoOpen,
                  relPath: _currentRelPath,
                  onClose: _close,
                  onToggleFavorite: _toggleFavorite,
                  onRotate: _rotate,
                  onDownload: _download,
                  onSaveToDevice: widget.onSaveToDevice,
                  onSaveToFiles: widget.onSaveToFiles,
                  onEdit: canEdit ? _edit : null,
                  onToggleSidebar: _toggleInfo,
                  onShowShortcuts: () => _showShortcutsDialog(context),
                  moreMenu: moreMenu,
                ),
              ),
              bottomNavigationBar: isDesktop || hasHorizontalHinge
                  ? null
                  : actionBar,
              body: isDesktop
                  ? desktopBody
                  : MobileBody(
                      photoArea: clickablePhoto,
                      bottomBar: hasHorizontalHinge ? actionBar : null,
                      sidebarOpen: _infoOpen,
                      onDismissInfo: _closeInfo,
                      drawerController: _drawerController,
                      name: _currentName,
                      fileSize: fileSize,
                      metadata: metadata,
                      loading: _metadataLoading,
                      onAlbumTap: _navigateToAlbum,
                      caption: caption,
                      tags: tags,
                      onEditLocation: canEditLocation ? _editLocation : null,
                      onEditDate: editDate,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  void _showShortcutsDialog(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text(
          'Keyboard shortcuts',
          style: TextStyle(color: Colors.white),
        ),
        content: const SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ShortcutRow(
                shortcut: '← →',
                description: 'Previous / Next photo',
              ),
              ShortcutRow(shortcut: 'F', description: 'Toggle favorite'),
              ShortcutRow(shortcut: 'R', description: 'Rotate 90° clockwise'),
              ShortcutRow(shortcut: 'I', description: 'Toggle info panel'),
              ShortcutRow(shortcut: 'Esc', description: 'Close viewer'),
              ShortcutRow(shortcut: '?', description: 'Show this help'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close', style: TextStyle(color: Colors.white70)),
          ),
        ],
      ),
    );
  }
}
