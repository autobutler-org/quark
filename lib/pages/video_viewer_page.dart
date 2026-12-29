import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/file_viewer_chrome.dart';
import 'package:quark/widgets/image_viewer/photo_pull.dart';
import 'package:quark/widgets/layout/pull_to_dismiss.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/controllers/subtitle_controller.dart';
import 'package:quark/controllers/trim_controller.dart';
import 'package:quark/controllers/up_next_controller.dart';
import 'package:quark/controllers/video_chapters_controller.dart';
import 'package:quark/controllers/video_edit_controller.dart';
import 'package:quark/controllers/video_playback_controller.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/models/up_next_episode.dart';
import 'package:quark/models/video_session.dart';
import 'package:quark/router.dart';
import 'package:quark/services/playback_position_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/local_media_proxy.dart';
import 'package:quark/services/picture_in_picture.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/utils/media_autoplay.dart';
import 'package:quark/utils/video_frame_capture.dart';
import 'package:quark/widgets/sharing/share_file_button.dart';
import 'package:quark/widgets/video_viewer/fullscreen_video_page.dart';
import 'package:quark/widgets/video_viewer/inline_video_player.dart';
import 'package:quark/widgets/video_viewer/convert_video.dart';
import 'package:go_router/go_router.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:video_player/video_player.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Full-screen player for a video file on the Quark.
///
/// Beside resume and subtitles, it marks the chapters of the chapter file
/// beside the video on the seek bar and lists them, and, given
/// [onPlayNext], counts down to the next episode in the last seconds of one
/// in a TV library and plays it unless the user cancels (#4711).
///
/// A swipe down closes it the way its back button does, with the photo
/// viewer's pull (#5729). Not in the split view, nor while trimming or
/// editing, where a stray swipe would lose the work.
class VideoViewerPage extends StatefulWidget {
  final Uri url;
  final String name;

  /// Whether playback may start without the user pressing play.
  final bool Function() canAutoplay;

  /// Closes the player from its back button. Null leaves the app bar's own,
  /// which pops the route this player was pushed on.
  final VoidCallback? onClose;

  /// Reads where the user left off in this video.
  final LoadPlayback loadPlayback;

  /// Stores how far playback has reached.
  final SavePlayback savePlayback;

  /// Marks this video watched or unwatched.
  final SetPlaybackWatched setPlaybackWatched;

  /// Lists the formats [convertVideo] can offer for this file.
  final LoadTranscodeFormatsFn loadTranscodeFormats;

  /// Queues the conversion [convertVideo] starts.
  final TranscodeVideoFn transcodeVideo;

  /// Queues the trim Save Clip starts.
  final TrimVideoFn trimVideo;

  /// Loads saved video edit instructions and original state (#4210).
  final LoadVideoEditFn loadVideoEdit;

  /// Queues a video edit job (rotate, flip, crop, color) (#4210).
  final EditVideoFn editVideo;

  /// Reverts a video back to its original (#4210).
  final RevertVideoEditFn revertVideoEdit;

  /// Where the trim's job is followed; null is [JobsController.instance].
  final JobsController? jobs;

  /// Builds the subtitles of the video the URL names: the files beside it
  /// and the account's choices.
  final CreateSubtitles createSubtitles;

  /// Reads the chapters of the video the URL names.
  final LoadChapters loadChapters;

  /// Reads the episode after the video the URL names.
  final LoadNextEpisode loadNextEpisode;

  /// Opens the next episode in place of this one, when its countdown runs
  /// out or the user picks Play now. Null offers no next episode.
  final ValueChanged<UpNextEpisode>? onPlayNext;

  /// Plays the video and offers nothing that writes: no Save frame, Trim,
  /// Convert or watched mark, no subtitles from beside the file, and no
  /// Download when it will not play. A version history preview streams a
  /// version this way, so nothing on it can land beside the live file
  /// (#4737).
  final bool readOnly;

  const VideoViewerPage({
    super.key,
    required this.url,
    required this.name,
    this.canAutoplay = canAutoplayMedia,
    this.onClose,
    this.loadPlayback = PlaybackPositionService.get,
    this.savePlayback = PlaybackPositionService.save,
    this.setPlaybackWatched = PlaybackPositionService.setWatched,
    this.loadTranscodeFormats = FilesService.listTranscodeFormats,
    this.transcodeVideo = FilesService.transcodeVideo,
    this.trimVideo = FilesService.trimVideo,
    this.loadVideoEdit = FilesService.getVideoEdit,
    this.editVideo = FilesService.editVideo,
    this.revertVideoEdit = FilesService.revertVideoEdit,
    this.jobs,
    this.createSubtitles = subtitlesFromQuark,
    this.loadChapters = PlaybackPositionService.chapters,
    this.loadNextEpisode = PlaybackPositionService.nextEpisode,
    this.onPlayNext,
    this.readOnly = false,
  });

  @override
  State<VideoViewerPage> createState() => _VideoViewerPageState();
}

class _VideoViewerPageState extends State<VideoViewerPage> {
  // The player and what goes with it, until this page closes or leaves it to
  // the small window (#5840).
  VideoSession? _session;
  VideoPlayerController? get _controller => _session?.player;
  // Resume position and watched state; null when the URL names no file.
  VideoPlaybackController? _playback;
  // The subtitle files beside the video; null when the URL names no file.
  SubtitleController? _subtitles;
  // The chapters from the file beside the video; null when the URL names no
  // file.
  VideoChaptersController? _chapters;
  // The next episode; null when the URL names no file or nothing can play
  // next.
  UpNextController? _upNext;
  // Saved and draft video edits (rotate, flip, crop, color); null when the
  // URL names no file or readOnly is set (#4210).
  VideoEditController? _videoEdit;
  int _mediaReloads = 0;
  // The full-screen route while it is open, closed before the next episode.
  Route<void>? _fullscreen;
  bool _loading = true;
  // Whether the video is at the place it was left at, so that the small
  // window can take over.
  bool _canShrink = false;
  String? _errorMessage;
  bool _isUnsupportedFormat = false;
  bool _downloading = false;
  bool _savingFrame = false;
  // How far a swipe down has pulled the video, for the bar to fade with.
  final _pull = ValueNotifier<PhotoPull>(photoAtRest);
  bool _trimMode = false;
  // The clip being saved, whose progress and Cancel replace the bar's
  // actions until its job ends.
  late final TrimController _trim = TrimController(
    trimVideo: widget.trimVideo,
    jobs: widget.jobs,
  )..addListener(_onTrimChanged);
  // Trim handles as fractions [0.0, 1.0] of total duration.
  double _trimStart = 0.0;
  double _trimEnd = 1.0;

  static const _nonWebNativeExtensions = {
    '.mov',
    '.avi',
    '.mkv',
    '.wmv',
    '.flv',
    '.3gp',
  };

  bool _isNonWebNativeFormat(String name) {
    final lower = name.toLowerCase();
    return _nonWebNativeExtensions.any((ext) => lower.endsWith(ext));
  }

  /// A player the browser accepted but that has nothing to show: no duration,
  /// no frame, or an error. That is the black picture with live controls.
  bool _hasDecodedPicture(VideoPlayerValue value) {
    return value.isInitialized &&
        !value.hasError &&
        value.duration > Duration.zero &&
        value.size.width > 0 &&
        value.size.height > 0;
  }

  /// Copy for a file that will not play, and whether Download belongs with it.
  ///
  /// A container the browser will not open names that container. A player that
  /// opened and then produced no picture names the codec. Anything else keeps
  /// the generic sentence, which does not offer a download.
  ({String message, bool offerDownload}) _playbackFailure({
    required bool opened,
  }) {
    final extension = fileExtension(widget.name);
    final ext = extension.toUpperCase();
    // A .ts file holds picture and sound the browser can play in another
    // container, so the reason names the container and never the codec.
    if (extension == '.ts') {
      return (
        message: Errors.unsupportedVideoContainer(ext),
        offerDownload: true,
      );
    }
    // .mov is in the non-web list, which is the right answer when the
    // browser refuses the file outright. Once it has opened and still has
    // no picture, the container is fine and the codec is not.
    if (_isNonWebNativeFormat(widget.name) &&
        !(opened && extension == '.mov')) {
      return (message: Errors.unsupportedVideoFormat(ext), offerDownload: true);
    }
    if (opened) {
      return (message: Errors.unsupportedVideoCodec, offerDownload: true);
    }
    return (message: Errors.unplayableMedia, offerDownload: false);
  }

  /// Drops [controller] and shows why this file will not play.
  Future<void> _failPlayback({
    required bool opened,
    VideoPlayerController? controller,
    LocalMediaProxy? proxy,
  }) async {
    if (!mounted || _errorMessage != null) {
      await controller?.dispose();
      await proxy?.close();
      return;
    }
    final failure = _playbackFailure(opened: opened);
    // The player goes, and with it any pull under way.
    _pull.value = photoAtRest;
    setState(() {
      _loading = false;
      _errorMessage = failure.message;
      _isUnsupportedFormat = failure.offerDownload;
    });
    await controller?.dispose();
    await proxy?.close();
  }

  /// Shows [session], and follows its player for as long as this page has it.
  void _show(VideoSession session) {
    setState(() {
      _session = session;
      _loading = false;
    });
    _passOnEdits();
    session.player.addListener(_onPlayer);
    VideoWindowController.instance.own(session);
    // It may have failed in the small window.
    _onPlayer();
  }

  /// Gives up the player, for the caller to pass on or dispose.
  VideoSession? _letGo() {
    final session = _session;
    if (session == null) return null;
    session.player.removeListener(_onPlayer);
    VideoWindowController.instance.disown(session);
    _session = null;
    return session;
  }

  /// Replaces the player when a decode error arrives after it was shown, and
  /// plays the next episode when its countdown is out.
  void _onPlayer() {
    final session = _session;
    if (session == null) return;
    final value = session.player.value;
    if (value.isPlaying) VideoWindowController.instance.own(session);
    if (value.hasError && _errorMessage == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _session != session) return;
        _failSession();
      });
      return;
    }
    if (_upNext?.countdownLeft(value.position, value.duration) ==
        Duration.zero) {
      _playNext();
    }
  }

  /// Drops the player shown and says why this file will not play. The place
  /// goes on being this page's, for the watched mark.
  Future<void> _failSession() async {
    final session = _letGo();
    await _failPlayback(opened: true);
    await session?.disposePlayer();
  }

  bool _canTrim(VideoPlayerController? controller) {
    final value = controller?.value;
    return value != null &&
        value.isInitialized &&
        !value.hasError &&
        value.duration > Duration.zero;
  }

  bool _canSaveFrame(VideoPlayerController? controller) {
    final value = controller?.value;
    return value != null &&
        value.isInitialized &&
        !value.hasError &&
        value.size.width > 0 &&
        value.size.height > 0;
  }

  @override
  void initState() {
    super.initState();
    final params = widget.url.queryParameters;
    final relPath = params['filePath'] ?? '';
    final held = VideoWindowController.instance.claim(_sessionId);
    if (relPath.isNotEmpty && !widget.readOnly) {
      _playback =
          held?.playback ??
          VideoPlaybackController(
            relPath: relPath,
            serial: params['serial'],
            load: widget.loadPlayback,
            save: widget.savePlayback,
            setWatched: widget.setPlaybackWatched,
          );
      _subtitles = widget.createSubtitles(relPath, params['serial'])..load();
      _chapters = VideoChaptersController(
        relPath: relPath,
        serial: params['serial'],
        load: widget.loadChapters,
      )..load();
      if (widget.onPlayNext != null) {
        _upNext = UpNextController(
          relPath: relPath,
          serial: params['serial'],
          load: widget.loadNextEpisode,
        )..load();
      }
      _videoEdit =
          VideoEditController(
              relPath: relPath,
              serial: params['serial'],
              loadVideoEdit: widget.loadVideoEdit,
              editVideo: widget.editVideo,
              revertVideoEdit: widget.revertVideoEdit,
              jobs: widget.jobs,
              onFileChanged: _reloadVideoStream,
            )
            ..addListener(_onVideoEditChanged)
            ..load();
    }
    if (held == null) {
      _initializePlayer();
      return;
    }
    // The small window shows the picture for the rest of this frame.
    _session = held;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _show(held);
      setState(() => _canShrink = true);
    });
  }

  /// Which video this is, for the small window to be taken back by a page
  /// opened on the same one.
  Object get _sessionId {
    final params = widget.url.queryParameters;
    final relPath = params['filePath'] ?? '';
    return relPath.isEmpty || widget.readOnly
        ? widget.url
        : (relPath, params['serial'] ?? '');
  }

  Uri _effectiveMediaUrl() {
    if (_mediaReloads == 0) return widget.url;
    final params = Map<String, String>.from(widget.url.queryParameters);
    params['_rev'] = '$_mediaReloads';
    return widget.url.replace(queryParameters: params);
  }

  Future<void> _reloadVideoStream() async {
    if (!mounted) return;
    _mediaReloads++;
    _pull.value = photoAtRest;
    await _letGo()?.disposePlayer();
    if (!mounted) return;
    await _initializePlayer();
  }

  /// The windows the video plays in show it edited too.
  void _passOnEdits() =>
      _session?.edits = _videoEdit?.displayedEdits ?? VideoPlaybackEdits.none;

  void _onVideoEditChanged() {
    _passOnEdits();
    if (mounted) setState(() {});
  }

  Future<void> _initializePlayer() async {
    setState(() {
      _loading = true;
      _canShrink = false;
      _errorMessage = null;
      _isUnsupportedFormat = false;
    });

    VideoPlayerController? controller;
    LocalMediaProxy? proxy;
    try {
      // A quark on the local network serves a self-signed cert that AVPlayer
      // and ExoPlayer both reject. Terminate TLS in Dart, where the app's
      // local-trust exception applies, and re-serve over loopback.
      final mediaUrl = _effectiveMediaUrl();
      if (mediaNeedsLocalProxy(mediaUrl)) {
        proxy = await LocalMediaProxy.start(mediaUrl);
      }
      controller = VideoPlayerController.networkUrl(
        proxy?.localUrl ?? mediaUrl,
        formatHint: _formatHintFromFileName(widget.name),
        videoPlayerOptions: pictureInPictureOptions,
      );
      await controller.initialize();
    } catch (e) {
      debugPrint('[video_viewer_page.dart] initialize error: $e');
      // A 404 or a 401 is not a codec problem, and issue #1627 is precisely
      // about that mislabelling. Prefer whatever the server actually said.
      final upstreamError = proxy?.lastUpstreamError;
      if (upstreamError != null) {
        await controller?.dispose();
        await proxy?.close();
        if (!mounted) return;
        setState(() {
          _loading = false;
          _isUnsupportedFormat = false;
          _errorMessage = upstreamError.userMessage;
        });
        return;
      }
      await _failPlayback(opened: false, controller: controller, proxy: proxy);
      return;
    }

    if (!mounted) {
      await controller.dispose();
      await proxy?.close();
      return;
    }

    // Initialized with no duration or no frame is a black player: the
    // controls run and nothing on screen says why (#3429).
    if (!_hasDecodedPicture(controller.value)) {
      await _failPlayback(opened: true, controller: controller, proxy: proxy);
      return;
    }

    final playback = _playback;
    final session = VideoSession(
      id: _sessionId,
      name: widget.name,
      player: controller,
      playback: playback,
      release: proxy?.close,
    );
    _show(session);

    if (playback != null) {
      // Bounded: a slow or failing Quark must not hold up playback.
      final resumeAt = await playback.load().timeout(
        const Duration(seconds: 2),
        onTimeout: () => null,
      );
      // The page's dispose has already disposed the player.
      if (!mounted) return;
      if (resumeAt != null && resumeAt < controller.value.duration) {
        await controller.seekTo(resumeAt);
        if (!mounted) return;
      }
      session.startSavingPlace();
    }
    setState(() => _canShrink = true);

    // Autoplay only when the browser will allow it. A tab opened straight
    // onto a video's URL has no user gesture behind it, and the browser
    // rejects play() there. video_player_web reports that rejection on the
    // event stream instead of throwing, which puts the controller into an
    // error state: the progress bar spins forever and play does nothing
    // (#2002). So a blocked play() cannot be tried and caught; skip it and
    // leave the video paused for the user to start.
    if (widget.canAutoplay()) {
      try {
        await controller.play();
      } catch (_) {
        // A native player that refuses to start leaves the video paused.
      }
    }
  }

  VideoFormat? _formatHintFromFileName(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.m3u8')) {
      return VideoFormat.hls;
    }
    if (lower.endsWith('.mpd')) {
      return VideoFormat.dash;
    }
    if (lower.endsWith('.ism') || lower.endsWith('.isml')) {
      return VideoFormat.ss;
    }
    return VideoFormat.other;
  }

  @override
  void dispose() {
    // The listener has kept the last position current; save it before the
    // player goes. The request outlives the page, its reply is dropped.
    final session = _session;
    if (session != null) {
      session.player.removeListener(_onPlayer);
      VideoWindowController.instance.close(session);
    } else {
      _playback?.flush();
      _playback?.dispose();
    }
    _subtitles?.dispose();
    _chapters?.dispose();
    _upNext?.dispose();
    _videoEdit?.removeListener(_onVideoEditChanged);
    _videoEdit?.dispose();
    // The job goes on without the viewer; its toast is the app's.
    _trim.dispose();
    _pull.dispose();
    super.dispose();
  }

  void _onTrimChanged() {
    if (mounted) setState(() {});
  }

  /// Leaves the way the bar's back button does.
  void _close() {
    final onClose = widget.onClose;
    onClose != null ? onClose() : Navigator.of(context).maybePop();
  }

  /// Goes back to where the video was opened from, and leaves it playing in
  /// the small window (#5840).
  void _shrink() {
    final session = _session;
    if (session == null) return;
    final router = GoRouter.of(context);
    final params = widget.url.queryParameters;
    _letGo();
    // It goes on saving the place.
    setState(() => _playback = null);
    session.expand = () => openFilePage(
      router,
      AppRoutes.viewFilePath(
        params['filePath']!,
        serial: params['serial'],
        from: router.state.uri.toString(),
      ),
    );
    VideoWindowController.instance.shrink(session);
    _close();
  }

  Future<void> _openFullscreen() async {
    final controller = _controller;
    if (controller == null) {
      return;
    }

    final route = MaterialPageRoute<void>(
      builder: (_) => FullscreenVideoPage(
        controller: controller,
        subtitles: _subtitles,
        chapters: _chapters,
        upNext: _upNext,
        onPlayNext: _upNext == null ? null : _playNext,
        edits: _videoEdit?.displayedEdits ?? VideoPlaybackEdits.none,
      ),
    );
    _fullscreen = route;
    await Navigator.of(context).push(route);
    if (identical(_fullscreen, route)) _fullscreen = null;

    if (mounted) {
      setState(() {});
    }
  }

  /// Opens the next episode, once, closing full screen first so it opens in
  /// the viewer.
  void _playNext() {
    final next = _upNext?.claim();
    final onPlayNext = widget.onPlayNext;
    if (!mounted || next == null || onPlayNext == null) return;
    final fullscreen = _fullscreen;
    if (fullscreen != null && fullscreen.isActive) {
      Navigator.of(context).removeRoute(fullscreen);
    }
    onPlayNext(next);
  }

  Future<void> _downloadVideo() async {
    setState(() => _downloading = true);
    // The media URL carries the file's path and serial as query parameters;
    // its own path is the download endpoint, not the file.
    final params = widget.url.queryParameters;
    await downloadViewedFile(
      context,
      path: params['filePath'] ?? '',
      serial: params['serial'],
      name: widget.name,
    );
    if (mounted) setState(() => _downloading = false);
  }

  void _enterTrimMode() {
    // The Quark refuses to cut a transport stream however well it plays, so
    // say so before the trim bar promises a clip (#3424).
    final extension = fileExtension(widget.name);
    if (extension == '.ts') {
      showMessage(context, Errors.cantTrimContainer(extension.toUpperCase()));
      return;
    }
    final controller = _controller;
    if (controller == null || !_canTrim(controller)) {
      showMessage(context, Errors.trimUnavailable);
      return;
    }
    controller.pause();
    setState(() {
      _trimMode = true;
      _trimStart = 0.0;
      _trimEnd = 1.0;
    });
  }

  Future<void> _exportTrim() async {
    final controller = _controller;
    if (controller == null || !_canTrim(controller)) {
      showMessage(context, Errors.trimUnavailable);
      return;
    }
    if (_trim.isBusy) return;

    final params = widget.url.queryParameters;
    final relPath = params['filePath'] ?? '';
    final serial = params['serial'];
    if (relPath.isEmpty) {
      showMessage(context, Errors.trimPathUnknown);
      return;
    }

    final totalMs = controller.value.duration.inMilliseconds;
    final refusal = await _trim.start(
      relPath: relPath,
      serial: serial,
      startMs: (_trimStart * totalMs).round(),
      endMs: (_trimEnd * totalMs).round(),
    );
    if (!mounted) return;
    if (refusal != null) {
      showMessage(context, refusal);
      return;
    }
    // The bar shows the job's progress from here; the saved toast is the
    // job announcement's.
    setState(() {
      _trimMode = false;
      _trimStart = 0.0;
      _trimEnd = 1.0;
    });
  }

  Future<void> _cancelTrim() async {
    final refusal = await _trim.cancel();
    if (refusal != null && mounted) showMessage(context, refusal);
  }

  void _enterEditMode() {
    final edit = _videoEdit;
    if (edit == null) {
      showMessage(context, Errors.videoEditPathUnknown);
      return;
    }
    final controller = _controller;
    if (controller == null || !_canSaveFrame(controller)) {
      showMessage(context, Errors.videoEditUnavailable);
      return;
    }
    controller.pause();
    edit.enterEdit();
  }

  Future<void> _cancelEditMode() async {
    final edit = _videoEdit;
    if (edit == null || !edit.isEditing) return;
    if (edit.hasChanges) {
      final discard = await confirmDestructive(
        context,
        title: 'Discard your changes?',
        body: 'The video stays as it was before you started editing.',
        keyPrefix: 'video_edit_discard',
        confirmLabel: 'Discard',
      );
      if (!discard || !mounted) return;
    }
    edit.exitEdit();
  }

  Future<void> _saveVideoEdit({required bool asCopy}) async {
    final edit = _videoEdit;
    if (edit == null || edit.isBusy) return;
    final refusal = await edit.save(asCopy: asCopy);
    if (!mounted) return;
    if (refusal != null) {
      showMessage(context, refusal);
    }
  }

  Future<void> _cancelVideoEditJob() async {
    final edit = _videoEdit;
    if (edit == null) return;
    final refusal = await edit.cancelJob();
    if (refusal != null && mounted) showMessage(context, refusal);
  }

  Future<void> _revertVideoEdit() async {
    final edit = _videoEdit;
    if (edit == null || !edit.hasSavedEdits) return;
    final confirmed = await confirmDestructive(
      context,
      title: 'Revert to original?',
      body:
          'Your edits to this video will be undone and the original file '
          'restored.',
      keyPrefix: 'video_edit_revert',
      confirmLabel: 'Revert',
    );
    if (!confirmed || !mounted) return;
    final result = await edit.revert();
    if (!mounted) return;
    if (result.error != null) {
      showMessage(context, result.error!);
      return;
    }
    showMessage(context, 'Reverted ${widget.name} to its original.');
    if (result.reloadedFile) {
      await _reloadVideoStream();
    }
  }

  double _orientedAspectRatio(
    VideoPlayerController controller,
    VideoPlaybackEdits edits,
  ) {
    final raw = controller.value.aspectRatio;
    final safe = raw.isFinite && raw > 0 ? raw : 16 / 9;
    final turns = (((edits.rotation % 360) + 360) % 360) ~/ 90;
    return turns.isOdd ? 1 / safe : safe;
  }

  Future<void> _saveFrame() async {
    final controller = _controller;
    if (controller == null || !_canSaveFrame(controller)) {
      showMessage(context, Errors.saveFrameUnavailable);
      return;
    }
    if (_savingFrame) return;

    // Derive relPath and serial from the media URL query parameters.
    final params = widget.url.queryParameters;
    final relPath = params['filePath'] ?? '';
    final serial = params['serial'];
    if (relPath.isEmpty) {
      showMessage(context, Errors.saveFramePathUnknown);
      return;
    }

    final wasPlaying = controller.value.isPlaying;
    if (wasPlaying) await controller.pause();

    final position = controller.value.position;

    if (!mounted) return;
    setState(() => _savingFrame = true);
    try {
      // The frame is grabbed here, from the player, and uploaded like any
      // other new file beside the video: the Quark decodes no video (#2380).
      final bytes = await captureVideoFrame(controller, _session!.pictureKey);
      final name = videoFrameFileName(widget.name, position);
      final landed = await FilesService.uploadBytes(
        parentPath(relPath),
        name,
        bytes,
        serial: serial,
        keepBoth: true,
      );
      if (!mounted) return;
      final fileName = (landed.isEmpty ? name : landed.first).split('/').last;
      showMessage(context, 'Frame saved as $fileName');
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'save the frame'));
    } finally {
      if (mounted) setState(() => _savingFrame = false);
      if (wasPlaying && _controller != null) await _controller!.play();
    }
  }

  Future<void> _toggleWatched() async {
    final playback = _playback;
    if (playback == null) return;
    final wasWatched = playback.watched;
    try {
      await playback.toggleWatched();
    } catch (e) {
      if (!mounted) return;
      showMessage(
        context,
        Errors.message(
          e,
          wasWatched
              ? 'mark the video as unwatched'
              : 'mark the video as watched',
        ),
      );
    }
  }

  Future<void> _share() => shareOpenFile(
    context,
    path: widget.url.queryParameters['filePath'] ?? '',
    deviceSerial: widget.url.queryParameters['serial'] ?? '',
  );

  Future<void> _convert() {
    final params = widget.url.queryParameters;
    return convertVideo(
      context,
      relPath: params['filePath'] ?? '',
      serial: params['serial'],
      loadFormats: widget.loadTranscodeFormats,
      transcode: widget.transcodeVideo,
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final playback = _playback;
    final videoEdit = _videoEdit;
    final isEditingVideo = videoEdit?.isEditing == true;
    final embedded = EmbeddedFilePaneScope.maybeOf(context) != null;
    final onSwipeDown = embedded || isEditingVideo || _trimMode ? null : _close;
    // A text button is drawn in the content's accent, which the chrome is not
    // a surface for (#2740).
    final tokens = QuarkTokens.of(context);
    final trimButtonStyle = TextButton.styleFrom(
      foregroundColor: embedded
          ? tokens.foreground
          : tokens.onChrome.foreground,
    );

    final player = controller == null
        ? const SizedBox.shrink()
        : InlineVideoPlayer(
            controller: controller,
            frameKey: _session?.pictureKey,
            onToggleFullscreen: _openFullscreen,
            trimMode: _trimMode,
            trimStart: _trimStart,
            trimEnd: _trimEnd,
            onTrimStartChanged: (v) => setState(() => _trimStart = v),
            onTrimEndChanged: (v) => setState(() => _trimEnd = v),
            subtitles: _subtitles,
            chapters: _chapters,
            upNext: _upNext,
            onPlayNext: _upNext == null ? null : _playNext,
            edits: videoEdit?.displayedEdits ?? VideoPlaybackEdits.none,
            showOriginal: videoEdit?.showOriginal ?? false,
            cropMode: isEditingVideo && videoEdit!.tool == VideoEditTool.crop,
            cropAspect: videoEdit?.cropAspect ?? VideoCropAspect.free,
            onCropChanged: videoEdit?.setCrop,
            onSwipeDown: onSwipeDown,
            pull: _pull,
            onSmallWindow:
                _canShrink && !_trimMode && !isEditingVideo && _playback != null
                ? _shrink
                : null,
          );

    return PopScope(
      canPop: !(isEditingVideo && videoEdit!.hasChanges),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && isEditingVideo) {
          _cancelEditMode();
        }
      },
      child: FileViewerChrome(
        name: widget.name,
        pull: _pull,
        onClose: isEditingVideo ? _cancelEditMode : widget.onClose,
        actions: [
          if (_trim.isBusy)
            TrimProgress(
              progress: _trim.progress,
              onCancel: _trim.isCanceling ? null : _cancelTrim,
            )
          else if (videoEdit?.isBusy == true)
            TrimProgress(
              progress: videoEdit!.progress,
              onCancel: videoEdit.isCanceling ? null : _cancelVideoEditJob,
              semanticsLabel: 'Saving video edits',
              cancelTooltip: 'Stop saving video edits',
            )
          else if (isEditingVideo)
            QuarkBarChip(
              key: const ValueKey('video_edit_show_original'),
              icon: videoEdit!.showOriginal
                  ? QuarkIcons.visibility_off
                  : QuarkIcons.visibility,
              label: videoEdit.showOriginal ? 'Show edited' : 'Show original',
              tooltip: 'Compare with the original video',
              onPressed: () =>
                  videoEdit.setShowOriginal(!videoEdit.showOriginal),
            )
          else if (_trimMode) ...[
            TextButton(
              style: trimButtonStyle,
              onPressed: _exportTrim,
              child: const Text('Save Clip'),
            ),
            TextButton(
              style: trimButtonStyle,
              onPressed: () => setState(() {
                _trimMode = false;
                _trimStart = 0.0;
                _trimEnd = 1.0;
              }),
              child: const Text('Cancel'),
            ),
          ] else if (!widget.readOnly)
            QuarkBarMenuButton(
              buttonKey: const ValueKey('video_viewer_more'),
              icon: QuarkIcons.more_vert,
              tooltip: 'More options',
              // Saving a frame or reverting spins here until finished.
              isBusy: _savingFrame || (videoEdit?.isReverting ?? false),
              menuChildren: [
                if ((widget.url.queryParameters['filePath'] ?? '').isNotEmpty)
                  MenuItemButton(
                    key: const ValueKey('video_viewer_share'),
                    onPressed: _share,
                    child: const Text('Share…'),
                  ),
                MenuItemButton(
                  key: const ValueKey('video_viewer_save_frame'),
                  onPressed: _saveFrame,
                  child: const Text('Save frame'),
                ),
                MenuItemButton(
                  key: const ValueKey('video_viewer_trim'),
                  onPressed: _enterTrimMode,
                  child: const Text('Trim clip'),
                ),
                if (videoEdit != null)
                  MenuItemButton(
                    key: const ValueKey('video_viewer_edit'),
                    onPressed: _enterEditMode,
                    child: const Text('Edit video'),
                  ),
                if (videoEdit != null && videoEdit.hasSavedEdits)
                  MenuItemButton(
                    key: const ValueKey('video_viewer_revert'),
                    onPressed: _revertVideoEdit,
                    child: const Text('Revert to original'),
                  ),
                // Converting is most useful for a format the player cannot
                // open, so it is offered whether or not playback started.
                if ((widget.url.queryParameters['filePath'] ?? '').isNotEmpty)
                  MenuItemButton(
                    key: const ValueKey('video_viewer_convert'),
                    onPressed: _convert,
                    child: const Text('Convert…'),
                  ),
                if (playback != null)
                  ListenableBuilder(
                    listenable: playback,
                    builder: (context, _) => MenuItemButton(
                      key: ValueKey(
                        playback.watched
                            ? 'video_viewer_mark_unwatched'
                            : 'video_viewer_mark_watched',
                      ),
                      onPressed: _toggleWatched,
                      child: Text(
                        playback.watched
                            ? 'Mark as unwatched'
                            : 'Mark as watched',
                      ),
                    ),
                  ),
              ],
            ),
        ],
        body: _loading
            ? PullToDismiss(
                onSwipeDown: onSwipeDown,
                // Something to take hold of beside the loader.
                child: const ColoredBox(
                  color: Colors.transparent,
                  child: Center(child: QuarkLoader()),
                ),
              )
            : _errorMessage != null
            ? PullToDismiss(
                onSwipeDown: onSwipeDown,
                child: ColoredBox(
                  color: Colors.transparent,
                  child: Center(
                    child: EmptyStateWidget(
                      icon: _isUnsupportedFormat
                          ? QuarkIcons.video_file_outlined
                          : QuarkIcons.error_outline,
                      headline: _errorMessage!,
                      action: _isUnsupportedFormat && !widget.readOnly
                          ? FilledButton.icon(
                              onPressed: _downloading ? null : _downloadVideo,
                              icon: _downloading
                                  ? const QuarkLoader(size: 16)
                                  : const Icon(
                                      QuarkIcons.download_outlined,
                                      size: 16,
                                    ),
                              label: Text(
                                _downloading ? 'Downloading…' : 'Download',
                              ),
                            )
                          : null,
                    ),
                  ),
                ),
              )
            : controller != null && isEditingVideo
            ? QuarkMediaEditLayout(
                canvas: Center(child: player),
                controls: VideoEditControls(
                  tool: videoEdit!.tool,
                  turnDegrees: videoEdit.pendingRotateDelta,
                  edits: videoEdit.displayedEdits,
                  cropAspect: videoEdit.cropAspect,
                  canBakeRotation: videoEdit.canBakeRotation,
                  onToolChanged: videoEdit.setTool,
                  onTurnLeft: videoEdit.turnLeft,
                  onTurnRight: videoEdit.turnRight,
                  onToggleFlipHorizontal: videoEdit.toggleFlipHorizontal,
                  onToggleFlipVertical: videoEdit.toggleFlipVertical,
                  onResetRotate: videoEdit.canResetRotate
                      ? videoEdit.resetRotateAndFlip
                      : null,
                  onCropAspectChanged: (aspect) => videoEdit.setCropAspect(
                    aspect,
                    sourceAspectRatio: _orientedAspectRatio(
                      controller,
                      videoEdit.displayedEdits,
                    ),
                  ),
                  onResetCrop: videoEdit.displayedEdits.crop.isFull
                      ? null
                      : videoEdit.resetCrop,
                  onColorChanged: videoEdit.setColor,
                  onResetColor: videoEdit.displayedEdits.color.isIdentity
                      ? null
                      : videoEdit.resetColor,
                ),
                finishBar: PhotoEditFinishBar(
                  hasChanges: videoEdit.hasChanges,
                  isSaving: videoEdit.isBusy,
                  onCancel: _cancelEditMode,
                  onSaveCopy: videoEdit.canSaveCopy
                      ? () => _saveVideoEdit(asCopy: true)
                      : null,
                  onSave: () => _saveVideoEdit(asCopy: false),
                ),
              )
            : Center(child: player),
      ),
    );
  }
}
