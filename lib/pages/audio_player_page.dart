import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/lyrics_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_command.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/widgets/audio_player/play_queue_sheet.dart';
import 'package:quark/widgets/layout/file_viewer_chrome.dart';
import 'package:quark/services/local_media_proxy.dart';
import 'package:quark/services/now_playing_reporter.dart';
import 'package:quark/services/play_history_reporter.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/media_autoplay.dart';
import 'package:quark/widgets/audio_player/audio_controls.dart';
import 'package:quark/widgets/audio_player/audio_lyrics_panel.dart';
import 'package:quark/widgets/audio_player/error_view.dart';
import 'package:video_player/video_player.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Full-screen player for an audio file on the Quark. While it is open it
/// reports the track to the Quark through a [NowPlayingReporter], for a photo
/// frame signed in as this account to show (#4720).
///
/// It plays through the [PlayQueueController] (#2983). A file the queue is
/// already on, because a music page started it there, plays as part of that
/// queue; any other file becomes a queue of one, ahead of the tracks queued
/// by hand. Previous, next, shuffle and repeat move through the queue here,
/// in place: the page stays, the next file loads into a new player, the
/// report moves on to it without being cleared, and [onTrackChanged] says
/// which file is playing now. At the end of a track it moves on by itself.
///
/// A photo frame showing the track can play, pause and skip it (#4730): the
/// Quark sends this account's sessions a `music_command` naming the track the
/// frame showed, and the player acts on it only while that track plays.
///
/// The Lyrics button shows the track's lyrics under the controls (#4767),
/// read from the Quark's own files and following playback when they are
/// timed; they move on with the queue while shown.
class AudioPlayerPage extends StatefulWidget {
  final Uri url;
  final String name;

  /// Whether playback may start without the user pressing play.
  final bool Function() canAutoplay;

  /// Closes the player from its back button. Null leaves the app bar's own,
  /// which pops the route this player was pushed on.
  final VoidCallback? onClose;

  /// Makes the reporter for the file at a path on a drive (null for the
  /// internal one). A test passes one with fake calls.
  final NowPlayingReporter Function(String? serial, String relPath)
  nowPlayingReporter;

  /// Makes the play-history reporter for the file at a path on a drive (null
  /// for the internal one). A test passes one with fake calls.
  final PlayHistoryReporter Function(String? serial, String relPath)
  playHistoryReporter;

  /// The play queue; the app's own when null. A test passes its own.
  final PlayQueueController? queue;

  /// Called with the track the player moved on to from the queue.
  final ValueChanged<MusicTrack>? onTrackChanged;

  /// The URL a track at a path on a drive (null for the internal one) plays
  /// from. A test passes its own.
  final Uri Function(String relPath, {String? serial}) mediaUrl;

  /// The Quark's events, for a photo frame's play/pause and next. The app's
  /// own stream when null. A test passes its own.
  final Stream<FileEvent>? events;

  /// Fetches a track's lyrics; the Quark's when null. A test passes its own.
  final LyricsFetcher? fetchLyrics;

  const AudioPlayerPage({
    super.key,
    required this.url,
    required this.name,
    this.canAutoplay = canAutoplayMedia,
    this.onClose,
    this.nowPlayingReporter = _defaultReporter,
    this.playHistoryReporter = _defaultPlayHistoryReporter,
    this.queue,
    this.onTrackChanged,
    this.mediaUrl = FilesService.constructMediaUrl,
    this.events,
    this.fetchLyrics,
  });

  static NowPlayingReporter _defaultReporter(String? serial, String relPath) =>
      NowPlayingReporter(serial: serial, relPath: relPath);

  static PlayHistoryReporter _defaultPlayHistoryReporter(
    String? serial,
    String relPath,
  ) => PlayHistoryReporter(serial: serial, relPath: relPath);

  @override
  State<AudioPlayerPage> createState() => _AudioPlayerPageState();
}

class _AudioPlayerPageState extends State<AudioPlayerPage> {
  /// Previous within this far of a track's start goes to the track before;
  /// past it, back to this track's start.
  static const _restartAfter = Duration(seconds: 3);

  late final PlayQueueController _queue =
      widget.queue ?? PlayQueueController.instance;
  late final LyricsController _lyrics = LyricsController(
    fetch: widget.fetchLyrics,
  );

  /// Whether the lyrics show under the controls.
  bool _showLyrics = false;
  VideoPlayerController? _controller;
  LocalMediaProxy? _proxy;
  bool _loading = true;
  String? _errorMessage;
  bool _downloading = false;
  NowPlayingReporter? _nowPlaying;
  PlayHistoryReporter? _playHistory;
  StreamSubscription<FileEvent>? _commands;

  /// The track playing, from the queue. Null when the URL names no file,
  /// which leaves the queue alone.
  MusicTrack? _track;

  /// Counts loads, so a load overtaken by a later one gives up.
  int _loads = 0;

  /// Whether the player has moved on from the file it opened on.
  bool _moved = false;

  /// Whether this track's end has been handled; the player says it ended
  /// more than once.
  bool _ended = false;

  @override
  void initState() {
    super.initState();
    // The media URL names the file in its query, as for a download.
    final params = widget.url.queryParameters;
    final relPath = params['filePath'] ?? '';
    if (relPath.isNotEmpty) {
      final serial = params['serial'] ?? '';
      if (!_queue.isCurrent(relPath, serial)) {
        _queue.playOne(
          MusicTrack(relPath: relPath, serial: serial, title: widget.name),
        );
      }
      _track = _queue.current;
      _nowPlaying = widget.nowPlayingReporter(params['serial'], relPath);
      _playHistory = widget.playHistoryReporter(params['serial'], relPath);
      _queue.addListener(_onQueueChanged);
      _commands = (widget.events ?? EventsService.instance.events).listen(
        _onEvent,
      );
    }
    _load(widget.url);
  }

  /// Plays, pauses or skips when a photo frame asks, if it asks about the
  /// track playing here; a command for another track, another device's or one
  /// this player moved on from, is left alone.
  void _onEvent(FileEvent event) {
    final command = MusicCommand.fromEvent(event.kind, event.data);
    final track = _track;
    if (command == null ||
        track == null ||
        !command.isFor(serial: track.serial, relPath: track.relPath)) {
      return;
    }
    final controller = _controller;
    switch (command.action) {
      case MusicCommandAction.toggle:
        if (controller == null) return;
        controller.value.isPlaying ? controller.pause() : controller.play();
      case MusicCommandAction.next:
        if (_queue.hasNext) _next();
    }
  }

  void _onQueueChanged() {
    if (mounted) setState(() {});
  }

  /// Plays [url] in a new player, in place of the one before.
  Future<void> _load(Uri url) async {
    final load = ++_loads;
    // The player before is let go, not waited on, as when the page closes.
    _controller?.removeListener(_onPlayerValue);
    _controller?.dispose();
    _proxy?.close();
    setState(() {
      _controller = null;
      _proxy = null;
      _loading = true;
      _errorMessage = null;
      _ended = false;
    });

    VideoPlayerController? controller;
    LocalMediaProxy? proxy;
    try {
      // A quark on the local network serves a self-signed cert that the
      // native player refuses. Route through a loopback proxy that terminates
      // TLS in Dart, where the app's trust exception applies.
      if (mediaNeedsLocalProxy(url)) {
        proxy = await LocalMediaProxy.start(url);
      }
      controller = VideoPlayerController.networkUrl(proxy?.localUrl ?? url);
      await controller.initialize();
    } catch (e) {
      debugPrint('[audio_player_page.dart] initialize error: $e');
      await controller?.dispose();
      // If the server answered 404 or 401, say that. Blaming the codec sends
      // the user off re-encoding a file that was never the problem.
      final upstreamError = proxy?.lastUpstreamError;
      await proxy?.close();
      if (!mounted || load != _loads) return;
      // A track the queue moved on to is what is playing now, even though it
      // cannot: the report says so, rather than the track before.
      if (_moved) {
        _nowPlaying?.update(
          position: Duration.zero,
          duration: Duration.zero,
          playing: false,
        );
      }
      setState(() {
        _loading = false;
        _errorMessage =
            upstreamError?.userMessage ?? Errors.unsupportedAudioFormat;
      });
      return;
    }

    if (!mounted || load != _loads) {
      await controller.dispose();
      await proxy?.close();
      return;
    }

    setState(() {
      _controller = controller;
      _proxy = proxy;
      _loading = false;
    });
    controller.addListener(_onPlayerValue);

    // A play() the browser blocks for lack of a user gesture does not throw;
    // it leaves the controller in an error state where play does nothing
    // (#2002). Start playback only when the browser will allow it.
    if (widget.canAutoplay()) {
      try {
        await controller.play();
      } catch (_) {
        // A native player that refuses to start leaves the audio paused.
      }
    }
  }

  void _onPlayerValue() {
    final value = _controller?.value;
    if (value == null) return;
    _nowPlaying?.update(
      position: value.position,
      duration: value.duration,
      playing: value.isPlaying,
    );
    _playHistory?.update(
      position: value.position,
      duration: value.duration,
      playing: value.isPlaying,
      completed: value.isCompleted,
    );
    if (!value.isCompleted) {
      _ended = false;
    } else if (!_ended && _track != null) {
      _ended = true;
      _next(ended: true);
    }
  }

  /// Moves on to the queue's next track. At the end of a track repeating
  /// one, plays it again; at the end of the queue, stays.
  void _next({bool ended = false}) {
    final track = _queue.next(ended: ended);
    if (track == null) return;
    final controller = _controller;
    if (ended && _queue.repeat == MusicRepeatMode.one && controller != null) {
      // Wait past video_player's own completion pause().then(seekTo(duration))
      // so seekTo(zero) and the play-history reset happen after the end seek.
      controller.pause().then((_) {
        if (!mounted || _controller != controller) return;
        controller.seekTo(Duration.zero).then((_) {
          if (!mounted || _controller != controller) return;
          _playHistory?.reset();
          controller.play();
        });
      });
      return;
    }
    _switchTo(track);
  }

  /// Goes back to this track's start, or, near it, to the track before.
  void _previous() {
    final controller = _controller;
    final track =
        controller != null && controller.value.position > _restartAfter
        ? null
        : _queue.previous();
    if (track == null) {
      controller?.seekTo(Duration.zero);
    } else {
      _switchTo(track);
    }
  }

  void _switchTo(MusicTrack track) {
    final serial = track.serial.isEmpty ? null : track.serial;
    setState(() {
      _track = track;
      _moved = true;
    });
    _nowPlaying?.switchTo(serial: serial, relPath: track.relPath);
    _playHistory?.switchTo(serial: serial, relPath: track.relPath);
    if (_showLyrics) _lyrics.load(track);
    widget.onTrackChanged?.call(track);
    _load(widget.mediaUrl(track.relPath, serial: serial));
  }

  void _toggleLyrics() {
    setState(() => _showLyrics = !_showLyrics);
    final track = _track;
    if (_showLyrics && track != null) _lyrics.load(track);
  }

  void _showQueue() => showQuarkSheet<void>(
    context,
    title: 'Queue',
    scrollable: false,
    builder: (_) => PlayQueueSheet(queue: _queue),
  );

  @override
  void dispose() {
    _commands?.cancel();
    _queue.removeListener(_onQueueChanged);
    _lyrics.dispose();
    _controller?.removeListener(_onPlayerValue);
    _nowPlaying?.stop();
    _playHistory?.stop();
    _controller?.dispose();
    _controller = null;
    _proxy?.close();
    _proxy = null;
    super.dispose();
  }

  Future<void> _download() async {
    setState(() => _downloading = true);
    // The media URL carries the file's path and serial as query parameters;
    // its own path is the download endpoint, not the file.
    final params = widget.url.queryParameters;
    final track = _track;
    await downloadViewedFile(
      context,
      path: track?.relPath ?? params['filePath'] ?? '',
      serial: track == null
          ? params['serial']
          : (track.serial.isEmpty ? null : track.serial),
      name: _moved ? track!.relPath.split('/').last : widget.name,
    );
    if (mounted) setState(() => _downloading = false);
  }

  @override
  Widget build(BuildContext context) {
    final track = _track;
    return FileViewerChrome(
      name: _moved ? track!.title : widget.name,
      onClose: widget.onClose,
      hasDownloadAction: true,
      actions: [
        if (track != null)
          QuarkBarIconButton(
            key: const ValueKey('audio_player_lyrics'),
            icon: QuarkIcons.lyrics,
            tooltip: _showLyrics ? 'Hide lyrics' : 'Lyrics',
            selected: _showLyrics,
            onPressed: _toggleLyrics,
          ),
        if (track != null)
          QuarkBarIconButton(
            key: const ValueKey('audio_player_queue'),
            icon: QuarkIcons.queue_music,
            tooltip: 'Queue',
            onPressed: _showQueue,
          ),
        QuarkBarIconButton(
          key: const ValueKey('audio_player_download'),
          icon: QuarkIcons.download_outlined,
          tooltip: 'Download',
          isBusy: _downloading,
          onPressed: _download,
        ),
      ],
      body: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _loading
                  ? const QuarkLoader()
                  : _errorMessage != null
                  ? ErrorView(
                      message: _errorMessage!,
                      onDownload: _download,
                      downloading: _downloading,
                    )
                  : _controller != null
                  ? AudioControls(controller: _controller!)
                  : const SizedBox.shrink(),
              if (track != null)
                MusicQueueControls(
                  shuffle: _queue.shuffle,
                  repeat: _queue.repeat,
                  onShuffle: _queue.toggleShuffle,
                  onPrevious: _previous,
                  onNext: _queue.hasNext ? _next : null,
                  onRepeat: _queue.cycleRepeat,
                ),
              if (track != null && _showLyrics)
                AudioLyricsPanel(lyrics: _lyrics, player: _controller),
            ],
          ),
        ),
      ),
    );
  }
}
