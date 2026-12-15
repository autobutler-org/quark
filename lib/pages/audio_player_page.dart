import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/lyrics_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/widgets/audio_player/play_queue_sheet.dart';
import 'package:quark/widgets/layout/file_viewer_chrome.dart';
import 'package:quark/widgets/audio_player/audio_controls.dart';
import 'package:quark/widgets/audio_player/audio_lyrics_panel.dart';
import 'package:quark/widgets/audio_player/error_view.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Full-screen player for an audio file on the Quark, a view over the
/// app's one [MusicPlayerController] (#4764). Opening it plays the file it
/// was opened on, through the play queue (#2983), unless that file is
/// already playing; closing it leaves the music playing, and the mini player
/// bar at the bottom of the app takes over.
///
/// A photo frame's play/pause and next (#4730) reach the player whether or
/// not this page is open.
///
/// Previous, next, shuffle and repeat move through the queue here, in place:
/// the page stays, the next file loads, and [onTrackChanged] says which file
/// is playing now.
///
/// The Lyrics button shows the track's lyrics under the controls (#4767),
/// read from the Quark's own files and following playback when they are
/// timed; they move on with the queue while shown.
class AudioPlayerPage extends StatefulWidget {
  final Uri url;
  final String name;

  /// Closes the player from its back button. Null leaves the app bar's own,
  /// which pops the route this player was pushed on.
  final VoidCallback? onClose;

  /// The player; the app's own when null. A test passes its own.
  final MusicPlayerController? player;

  /// Called with the track the player moved on to from the queue.
  final ValueChanged<MusicTrack>? onTrackChanged;

  /// Fetches a track's lyrics; the Quark's when null. A test passes its own.
  final LyricsFetcher? fetchLyrics;

  const AudioPlayerPage({
    super.key,
    required this.url,
    required this.name,
    this.onClose,
    this.player,
    this.onTrackChanged,
    this.fetchLyrics,
  });

  @override
  State<AudioPlayerPage> createState() => _AudioPlayerPageState();
}

class _AudioPlayerPageState extends State<AudioPlayerPage> {
  late final MusicPlayerController _player =
      widget.player ?? MusicPlayerController.instance;
  late final LyricsController _lyrics = LyricsController(
    fetch: widget.fetchLyrics,
  );

  /// Whether the lyrics show under the controls.
  bool _showLyrics = false;
  bool _downloading = false;

  /// The track shown, to tell [AudioPlayerPage.onTrackChanged] when the
  /// player moves on from it.
  MusicTrack? _shown;

  /// Whether the player has moved on from the file it opened on.
  bool _moved = false;

  /// Whether the player has been told this page is on screen.
  bool _viewOpen = false;

  @override
  void initState() {
    super.initState();
    _player.open(widget.url, widget.name);
    _shown = _player.track;
    _player.addListener(_onPlayerChanged);
    // The mini bar sits above the router, and is told once this frame is
    // built rather than in the middle of building it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _viewOpen = true;
      _player.openView();
    });
  }

  void _onPlayerChanged() {
    final track = _player.track;
    if (track != null && !identical(track, _shown)) {
      _shown = track;
      _moved = true;
      widget.onTrackChanged?.call(track);
      if (_showLyrics) _lyrics.load(track);
    }
    if (mounted) setState(() {});
  }

  void _toggleLyrics() {
    setState(() => _showLyrics = !_showLyrics);
    final track = _player.track;
    if (_showLyrics && track != null) _lyrics.load(track);
  }

  void _showQueue() => showQuarkSheet<void>(
    context,
    title: 'Queue',
    scrollable: false,
    builder: (_) => PlayQueueSheet(queue: _player.queue),
  );

  @override
  void dispose() {
    _player.removeListener(_onPlayerChanged);
    _lyrics.dispose();
    if (_viewOpen) {
      final player = _player;
      // Told after the frame, as when it opened: the tree is locked now.
      WidgetsBinding.instance.addPostFrameCallback((_) => player.closeView());
      WidgetsBinding.instance.scheduleFrame();
    }
    super.dispose();
  }

  Future<void> _download() async {
    setState(() => _downloading = true);
    // The media URL carries the file's path and serial as query parameters;
    // its own path is the download endpoint, not the file.
    final params = widget.url.queryParameters;
    final track = _player.track;
    await downloadViewedFile(
      context,
      path: track?.relPath ?? params['filePath'] ?? '',
      serial: track == null
          ? params['serial']
          : (track.serial.isEmpty ? null : track.serial),
      name: _moved && track != null
          ? track.relPath.split('/').last
          : widget.name,
    );
    if (mounted) setState(() => _downloading = false);
  }

  @override
  Widget build(BuildContext context) {
    final track = _player.track;
    final player = _player.player;
    final error = _player.error;
    final queue = _player.queue;
    return FileViewerChrome(
      name: _moved && track != null ? track.title : widget.name,
      onClose: widget.onClose,
      hasDownloadAction: true,
      actions: [
        if (track != null)
          QuarkBarIconButton(
            key: const ValueKey('audio_player_queue'),
            icon: QuarkIcons.queue_music,
            tooltip: 'Queue',
            onPressed: _showQueue,
          ),
        if (track != null)
          QuarkBarIconButton(
            key: const ValueKey('audio_player_lyrics'),
            icon: QuarkIcons.lyrics,
            tooltip: _showLyrics ? 'Hide lyrics' : 'Lyrics',
            selected: _showLyrics,
            onPressed: _toggleLyrics,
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
              _player.loading
                  ? const QuarkLoader()
                  : error != null
                  ? ErrorView(
                      message: error,
                      onDownload: _download,
                      downloading: _downloading,
                    )
                  : player != null
                  ? AudioControls(
                      controller: player,
                      muted: _player.muted,
                      onToggleMute: _player.toggleMute,
                    )
                  : const SizedBox.shrink(),
              if (track != null)
                MusicQueueControls(
                  shuffle: queue.shuffle,
                  repeat: queue.repeat,
                  onShuffle: queue.toggleShuffle,
                  onPrevious: _player.previous,
                  onNext: queue.hasNext ? _player.next : null,
                  onRepeat: queue.cycleRepeat,
                ),
              if (track != null && _showLyrics)
                AudioLyricsPanel(lyrics: _lyrics, player: player),
            ],
          ),
        ),
      ),
    );
  }
}
