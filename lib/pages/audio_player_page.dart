import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/audio_bookmarks_controller.dart';
import 'package:quark/controllers/audio_edit_controller.dart';
import 'package:quark/controllers/audio_waveform_controller.dart';
import 'package:quark/controllers/lyrics_controller.dart';
import 'package:quark/controllers/lyrics_lookup_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/video_chapters_controller.dart';
import 'package:quark/models/audiobook_manifest.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/demo_library.dart';
import 'package:quark/services/playback_position_service.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/widgets/audio_player/play_queue_sheet.dart';
import 'package:quark/widgets/sharing/share_file_button.dart';
import 'package:quark/widgets/video_viewer/chapter_sheet.dart';
import 'package:quark/widgets/layout/file_viewer_chrome.dart';
import 'package:quark/widgets/audio_player/add_bookmark_dialog.dart';
import 'package:quark/widgets/audio_player/audio_bookmarks_sheet.dart';
import 'package:quark/widgets/audio_player/audio_chapters_panel.dart';
import 'package:quark/widgets/audio_player/audio_compact_controls.dart';
import 'package:quark/widgets/audio_player/audio_controls.dart';
import 'package:quark/widgets/audio_player/audio_lyrics_panel.dart';
import 'package:quark/widgets/audio_player/audio_trim_panel.dart';
import 'package:quark/widgets/audio_player/error_view.dart';
import 'package:quark/widgets/music/music_keyboard_shortcuts.dart';
import 'package:quark/widgets/music/music_shortcuts_dialog.dart';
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
/// The Lyrics button opens the track's lyrics (#4767), read from the Quark's
/// own files and following playback when they are timed; they move on with the
/// queue while shown. On phones lyrics fill the height above an anchored
/// compact playback bar, and on wide screens they sit side by side with the
/// controls.
///
/// A file with chapters, from a chapter file beside it or its own tags (an
/// audiobook's), shows the chapter playing under the controls with buttons
/// to the chapters either side; tapping the chapter's name lists them all
/// (#2984). The bar gets no button of its own for them: a phone's has no
/// room for a fourth. A long file picks up where the account stopped; the
/// [MusicPlayerController] does that.
///
/// Long audio also gets an audiobook's row under the controls (#4931): skip
/// back 15 seconds and forward 30, a sleep timer of 15 to 60 minutes or to
/// the end of the chapter, showing the time left, and bookmarks with an
/// optional note, kept per account on the Quark. Its speed menu goes up to
/// 3x, and the speed picked is kept on the device for every long file.
///
/// A recording the Quark keeps a waveform for (#4929) shows it as the
/// scrubber, tapped or dragged to seek. A WAV with none yet is measured on
/// this device, as is an `.m4a` or `.opus` where the platform can decode it,
/// and the waveform handed to the Quark for next time; any other file keeps
/// the plain progress bar until one is kept. An [AudioWaveformController]
/// does that.
///
/// More options renames the file playing, keeping its extension, and plays
/// on from the new name; and trims it, with the video viewer's trim bar
/// under the controls and Save Clip and Cancel in the bar, into a new file
/// beside it (#4930). Both go through an [AudioEditController].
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

  /// Fetches a track's chapters; the Quark's when null. A test passes its
  /// own.
  final LoadChapters? loadChapters;

  /// Makes the bookmarks of a long file; the Quark's when null. A test
  /// passes its own.
  final AudioBookmarksController Function(String relPath, String? serial)?
  bookmarksFor;

  /// Looks the playing track's lyrics up online when the household allows
  /// it and the person asks; one talking to the Quark when null. A test
  /// passes its own.
  final LyricsLookupController? lookup;

  /// Renames and trims the file playing; one talking to the Quark when
  /// null. A test passes its own.
  final AudioEditController? edit;

  /// Reads and measures the waveform of the file playing; one talking to
  /// the Quark when null. A test passes its own.
  final AudioWaveformController? waveform;

  /// Audiobook manifest when playing a single-file or multi-file folder
  /// audiobook (#4932). When set, playback, chapters, resume, and bookmarks
  /// span the whole book seamlessly across files.
  final AudiobookManifest? audiobook;

  const AudioPlayerPage({
    super.key,
    required this.url,
    required this.name,
    this.onClose,
    this.player,
    this.onTrackChanged,
    this.fetchLyrics,
    this.lookup,
    this.loadChapters,
    this.bookmarksFor,
    this.edit,
    this.waveform,
    this.audiobook,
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
  late final LyricsLookupController _lookup =
      widget.lookup ?? LyricsLookupController(onSaved: _lyrics.reload);
  late final AudioEditController _edit = widget.edit ?? AudioEditController();
  late final AudioWaveformController _waveform =
      widget.waveform ?? AudioWaveformController();

  /// The chapters of the track shown, null before one is.
  VideoChaptersController? _chapters;

  /// The bookmarks of the track shown, made the first time they are wanted.
  AudioBookmarksController? _bookmarks;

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

  AudiobookManifest? get _audiobook => widget.audiobook ?? _player.audiobook;

  bool get _isFolderAudiobook => _audiobook?.isFolder ?? false;

  @override
  void initState() {
    super.initState();
    final audiobook = widget.audiobook;
    if (audiobook != null) {
      _player.openAudiobook(audiobook);
      _loadAudiobookChapters(audiobook);
    } else {
      _player.open(widget.url, widget.name);
      _loadChapters(_player.track);
    }
    _shown = _player.track;
    _loadWaveform(_shown);
    _player.addListener(_onPlayerChanged);
    _edit.addListener(_onPlayerChanged);
    _waveform.addListener(_onPlayerChanged);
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
      if (_showLyrics) _loadLyrics(track);
      if (widget.audiobook == null) _loadChapters(track);
      _loadWaveform(track);
    }
    if (mounted) setState(() {});
  }

  /// Reads or measures [track]'s waveform in place of the last track's.
  void _loadWaveform(MusicTrack? track) {
    _waveform.load(
      track?.relPath ?? '',
      serial: track == null ? null : serialOrNull(track.serial),
    );
  }

  /// Populates chapters directly from [manifest]'s unified chapter list.
  void _loadAudiobookChapters(AudiobookManifest manifest) {
    _chapters?.dispose();
    final items = manifest.chapterItems;
    _chapters =
        VideoChaptersController(
            relPath: manifest.relPath,
            serial: manifest.serialOrNull,
            load: (_, {serial}) async => items,
          )
          ..addListener(_onChaptersChanged)
          ..load();
  }

  /// Reads [track]'s chapters in place of the last track's.
  void _loadChapters(MusicTrack? track) {
    _chapters?.dispose();
    _chapters = track == null
        ? null
        : (VideoChaptersController(
              relPath: track.relPath,
              serial: track.serial.isEmpty ? null : track.serial,
              load: widget.loadChapters ?? PlaybackPositionService.chapters,
            )
            ..addListener(_onChaptersChanged)
            ..load());
  }

  void _onChaptersChanged() {
    if (mounted) setState(() {});
  }

  void _showChapters() {
    final chapters = _chapters;
    final player = _player.player;
    if (chapters == null || player == null) return;
    final book = _audiobook;
    showChapterSheet(
      context,
      chapters,
      player: book != null ? Listenable.merge([_player, player]) : player,
      position: () =>
          book != null ? _player.bookPosition : player.value.position,
      onSeek: book != null ? _player.seekAudiobook : player.seekTo,
    );
  }

  /// The bookmarks of the audiobook or track playing, in place of the last.
  AudioBookmarksController? _currentBookmarks() {
    final book = _audiobook;
    final track = _player.track;
    final relPath = book?.relPath ?? track?.relPath;
    if (relPath == null || relPath.isEmpty) return null;
    final serial = book != null
        ? book.serialOrNull
        : (track!.serial.isEmpty ? null : track.serial);
    final kept = _bookmarks;
    if (kept != null && kept.relPath == relPath && kept.serial == serial) {
      return kept;
    }
    kept?.dispose();
    return _bookmarks =
        widget.bookmarksFor?.call(relPath, serial) ??
        AudioBookmarksController(relPath: relPath, serial: serial);
  }

  void _addBookmark() {
    final bookmarks = _currentBookmarks();
    final player = _player.player;
    if (bookmarks == null || player == null) return;
    final position = _audiobook != null
        ? _player.bookPosition
        : player.value.position;
    showDialog<void>(
      context: context,
      builder: (_) =>
          AddBookmarkDialog(bookmarks: bookmarks, position: position),
    );
  }

  void _showBookmarks() {
    final bookmarks = _currentBookmarks();
    if (bookmarks == null) return;
    showAudioBookmarksSheet(
      context,
      bookmarks: bookmarks,
      onSeek: _audiobook != null ? _player.seekAudiobook : _player.seekTo,
    );
  }

  /// Sets the sleep timer for the end of the chapter playing: the next
  /// chapter's start, or the end of the book/file in the last.
  void _sleepAtChapterEnd() {
    final chapters = _chapters?.chapters ?? const <ChapterItem>[];
    final value = _player.player?.value;
    if (value == null) return;
    final book = _audiobook;
    final position = book != null ? _player.bookPosition : value.position;
    final duration = book != null ? _player.bookDuration : value.duration;
    final next = ChapterItem.indexAt(chapters, position) + 1;
    _player.sleepAt(next < chapters.length ? chapters[next].start : duration);
  }

  void _toggleLyrics() {
    setState(() => _showLyrics = !_showLyrics);
    final track = _player.track;
    if (_showLyrics && track != null) _loadLyrics(track);
  }

  /// Loads [track]'s lyrics from the Quark's files and readies the online
  /// lookup for it. Neither sends anything outside the Quark.
  void _loadLyrics(MusicTrack track) {
    _lyrics.load(track);
    _lookup.show(track);
    unawaited(_lookup.loadSettings());
  }

  void _showQueue() => showQuarkSheet<void>(
    context,
    title: 'Queue',
    scrollable: false,
    builder: (_) => PlayQueueSheet(
      queue: _player.queue,
      onTrackChanged: _player.playQueueCurrent,
    ),
  );

  @override
  void dispose() {
    _player.removeListener(_onPlayerChanged);
    _edit.removeListener(_onPlayerChanged);
    if (widget.edit == null) _edit.dispose();
    _waveform.removeListener(_onPlayerChanged);
    if (widget.waveform == null) _waveform.dispose();
    _lyrics.dispose();
    if (widget.lookup == null) _lookup.dispose();
    _chapters?.dispose();
    _bookmarks?.dispose();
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
      path:
          track?.relPath ??
          params['filePath'] ??
          DemoLibrary.pathForMediaUrl(widget.url) ??
          '',
      serial: track == null
          ? params['serial']
          : (track.serial.isEmpty ? null : track.serial),
      name: _moved && track != null
          ? track.relPath.split('/').last
          : widget.name,
    );
    if (mounted) setState(() => _downloading = false);
  }

  /// Asks for a new name for the file playing, keeping its extension, and
  /// renames it; the player then plays on from the new name.
  Future<void> _rename() async {
    final track = _player.track;
    if (track == null || track.relPath.isEmpty) {
      showMessage(context, Errors.recordingPathUnknown);
      return;
    }
    final name = track.relPath.split('/').last;
    final dot = name.lastIndexOf('.');
    final extension = dot > 0 ? name.substring(dot) : '';
    final stem = name.substring(0, name.length - extension.length);
    final newStem = await promptForNewFileName(
      context,
      title: 'Rename recording',
      hintText: 'Name',
      confirmLabel: 'Rename',
      initialName: stem,
    );
    if (newStem == null || newStem == stem || !mounted) return;
    final serial = serialOrNull(track.serial);
    final outcome = await _edit.rename(
      relPath: track.relPath,
      serial: serial,
      newName: '$newStem$extension',
    );
    final refusal = outcome.refusal;
    if (refusal != null && mounted) showMessage(context, refusal);
    final renamed = outcome.relPath;
    if (renamed == null) return;
    await _player.renamed(
      serial: track.serial,
      relPath: track.relPath,
      newRelPath: renamed,
    );
  }

  /// Queues the clip picked on the trim bar.
  Future<void> _saveTrim() async {
    final track = _player.track;
    final refusal = await _edit.saveTrim(
      relPath: track?.relPath ?? '',
      serial: track == null ? null : serialOrNull(track.serial),
      duration: _player.player?.value.duration ?? Duration.zero,
    );
    if (refusal != null && mounted) showMessage(context, refusal);
  }

  Future<void> _cancelTrim() async {
    final refusal = await _edit.trim.cancel();
    if (refusal != null && mounted) showMessage(context, refusal);
  }

  @override
  Widget build(BuildContext context) {
    final track = _player.track;
    final player = _player.player;
    final error = _player.error;
    final queue = _player.queue;
    final chapters = _chapters;
    final hasChapters = chapters != null && chapters.chapters.isNotEmpty;
    final book = _audiobook;
    final isFolderBook = _isFolderAudiobook;
    return MusicKeyboardShortcuts(
      player: _player,
      child: FileViewerChrome(
        name: book != null && book.title.isNotEmpty
            ? book.title
            : _moved && track != null
            ? track.title
            : widget.name,
        onClose: widget.onClose,
        hasDownloadAction: !isFolderBook,
        actions: [
          if (_edit.trim.isBusy)
            TrimProgress(
              progress: _edit.trim.progress,
              onCancel: _edit.trim.isCanceling ? null : _cancelTrim,
            )
          else if (_edit.trimming) ...[
            QuarkBarChip(
              key: const ValueKey('audio_player_trim_save'),
              icon: QuarkIcons.check,
              label: 'Save Clip',
              tooltip: 'Save Clip',
              onPressed: _saveTrim,
            ),
            QuarkBarChip(
              key: const ValueKey('audio_player_trim_cancel'),
              icon: QuarkIcons.close,
              label: 'Cancel',
              tooltip: 'Cancel',
              onPressed: _edit.stopTrimming,
            ),
          ] else if (!isFolderBook && track != null && track.relPath.isNotEmpty)
            QuarkBarMenuButton(
              buttonKey: const ValueKey('audio_player_more'),
              icon: QuarkIcons.more_vert,
              tooltip: 'More options',
              isBusy: _edit.renaming,
              menuChildren: [
                MenuItemButton(
                  key: const ValueKey('audio_player_share'),
                  onPressed: () => shareOpenFile(
                    context,
                    path: track.relPath,
                    deviceSerial: track.serial,
                  ),
                  child: const Text('Share…'),
                ),
                MenuItemButton(
                  key: const ValueKey('audio_player_rename'),
                  onPressed: _rename,
                  child: const Text('Rename…'),
                ),
                MenuItemButton(
                  key: const ValueKey('audio_player_trim'),
                  onPressed: player == null ? null : _edit.startTrimming,
                  child: const Text('Trim…'),
                ),
              ],
            ),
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
          if (!QuarkAppBar.isCompact(context))
            QuarkBarIconButton(
              key: const ValueKey('audio_player_shortcuts'),
              icon: QuarkIcons.keyboard_shortcuts,
              tooltip: 'Keyboard shortcuts (?)',
              onPressed: () => unawaited(MusicShortcutsDialog.show(context)),
            ),
          if (!isFolderBook)
            QuarkBarIconButton(
              key: const ValueKey('audio_player_download'),
              icon: QuarkIcons.download_outlined,
              tooltip: 'Download',
              isBusy: _downloading,
              onPressed: _download,
            ),
        ],
        body: MusicPlayerLyricsLayout(
          showLyrics: track != null && _showLyrics,
          controls: Column(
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
                      volume: _player.volume,
                      onVolume: _player.setVolume,
                      onTogglePlay: _player.togglePlay,
                      speed: _player.speed,
                      speeds: _player.speeds,
                      onSpeed: _player.setSpeed,
                      showSeekButtons: !_player.isLongAudio,
                      peaks: _waveform.peaks,
                    )
                  : const SizedBox.shrink(),
              if (player != null && error == null && _player.isLongAudio)
                MusicAudiobookControls(
                  key: const ValueKey('audio_player_audiobook_controls'),
                  onSkipBack: _player.skipBack,
                  onSkipForward: _player.skipForward,
                  skipBackBy: MusicPlayerController.skipBackBy,
                  skipForwardBy: MusicPlayerController.skipForwardBy,
                  sleepRemaining: _player.sleepRemaining,
                  onSleepAfter: _player.sleepAfter,
                  onSleepAtChapterEnd: hasChapters ? _sleepAtChapterEnd : null,
                  onSleepOff: _player.cancelSleep,
                  onAddBookmark: _addBookmark,
                  onOpenBookmarks: _showBookmarks,
                ),
              if (_edit.trimming && player != null)
                AudioTrimPanel(
                  player: player,
                  start: _edit.trimStart,
                  end: _edit.trimEnd,
                  onStartChanged: _edit.setTrimStart,
                  onEndChanged: _edit.setTrimEnd,
                ),
              if (hasChapters && player != null)
                AudioChaptersPanel(
                  chapters: chapters,
                  player: player,
                  listenable: book != null ? _player : null,
                  position: book != null ? () => _player.bookPosition : null,
                  onSeek: book != null ? _player.seekAudiobook : null,
                  onOpenList: _showChapters,
                ),
              if (track != null)
                MusicQueueControls(
                  shuffle: queue.shuffle,
                  repeat: queue.repeat,
                  onShuffle: queue.toggleShuffle,
                  onPrevious: _player.previous,
                  onNext: queue.hasNext ? _player.next : null,
                  onRepeat: queue.cycleRepeat,
                ),
            ],
          ),
          lyrics: AudioLyricsPanel(
            lyrics: _lyrics,
            lookup: _lookup,
            player: player,
          ),
          compactControls: AudioCompactControls(
            player: player,
            onTogglePlay: _player.togglePlay,
            onPrevious: _player.previous,
            onNext: queue.hasNext ? _player.next : null,
          ),
        ),
      ),
    );
  }
}
