// cspell:ignore unmuting unleveled

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/controllers/video_playback_controller.dart';
import 'package:quark/models/audiobook_manifest.dart';
import 'package:quark/models/media_session_item.dart';
import 'package:quark/models/music_command.dart';
import 'package:quark/models/music_gain.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/demo_library.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/media_session.dart';
import 'package:quark/services/media_session_coordinator.dart';
import 'package:quark/services/kiosk_speaker.dart';
import 'package:quark/services/music_engine.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/services/now_playing_reporter.dart';
import 'package:quark/services/play_history_reporter.dart';
import 'package:quark/services/playback_position_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/media_autoplay.dart';
import 'package:quark/utils/replay_gain.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The app's music playback (#4764): one player that outlives every page,
/// so leaving the full player keeps the music going and the mini player
/// bar at the bottom of the app can pause it or move it on.
///
/// It plays the [queue]'s track. [open] starts a file the full player was
/// opened on; [next] and [previous] move through the queue, and at the end
/// of a track it moves on by itself. While it plays it reports the track to
/// the Quark through a [NowPlayingReporter], for a photo frame signed in as
/// this account to show (#4720), and that frame can play, pause and skip it
/// (#4730): the Quark sends this account's sessions a `music_command` naming
/// the track the frame showed, and the player acts on it only while that
/// track is the one loaded, whether or not the full player is open. The
/// report moves from track to track
/// without being cleared, and [stop] clears it. It also records a play in
/// the account's history once a track has played long enough (#3284).
///
/// It shows the track to the system's now-playing session and answers the
/// system's media controls through a [MediaSession] (#4768): on the web,
/// hardware media keys and the browser's media controls; on a phone, the lock
/// screen and the media notification; on macOS and Linux, the desktop's media
/// controls (#4802, #5678). Playback carries on when the app goes to the background.
///
/// It levels each track's volume from the ReplayGain values in its tags in
/// the mode Settings picked (#4765), read when the track loads. The player
/// cannot go above full volume, so leveling only turns tracks down. The
/// volume level ([volume], #6087) is kept on this device and scales the
/// leveled volume. Mute is the player's, so it holds from track to track,
/// keeps the level, and unmuting goes back to it; changing the level
/// unmutes, and a level of 0 reads as muted.
///
/// The account's equalizer ([AppSettings.musicEqualizer], #4766) goes to the
/// engine when it is made and again on every change, and applies to
/// everything it plays, long audio included.
///
/// Long audio, an audiobook or a recording of [resumeFrom] or more, or any
/// `.m4b`, picks up where the signed-in user stopped (#2984): the position
/// is kept per account on the Quark, beside the videos' (#2985), so it
/// resumes on any device. It is saved every ten seconds while playing, at
/// once on pause, and when the player moves on to another track or is
/// closed. Played to its end, the file starts from the beginning next time.
/// Music shorter than that always starts at the top, and stores nothing.
///
/// Long audio also gets an audiobook's controls (#4931): it plays at the
/// speed this device keeps for it ([AppSettings.longAudioSpeed], 0.5x to 3x,
/// while music plays at its own), it skips back [skipBackBy] and forward
/// [skipForwardBy], from the page or the system's seek-back and seek-forward
/// controls, and a sleep timer pauses it after a while of playing or at a
/// position, the end of the chapter playing. The timer outlives the page
/// but not the track: a timer for a position goes with the track it is in.
///
/// The sound comes from a [MusicEngine], the music player's own audio
/// engine (#4766), which it creates the first time it plays and loads each
/// track into. Once a track is ready it gives the engine the queue's next
/// track as well (#4804), and when the engine moves on to it by itself the
/// queue follows without loading it again: gapless on native builds, a
/// track buffered ahead on the web. Its leveling is read ahead too, and
/// applies as the engine reports the move, a moment after the boundary
/// rather than on it.
///
/// It belongs to one sign-in, as the queue does. When the app signs out,
/// signs in as someone else or switches Quark, it stops, and the queue is
/// dropped along with its saved copy, so nothing plays on for the next
/// person. The position playing then is not saved, since the save would go
/// out as the next person. [start] restores the queue saved on this device; nothing plays
/// until the user presses play.
class MusicPlayerController extends ChangeNotifier {
  /// Plays [queue] (the app's own when null). [nowPlayingReporter] makes the
  /// reporter for a track, [playHistoryReporter] the one that records its
  /// plays, [mediaUrl] the URL a track plays from, and
  /// [canAutoplay] says whether playback may start without a press,
  /// [events] carries a photo frame's commands (the app's own stream when
  /// null), [mediaSession] is the system's now-playing session (its share of
  /// the app's one when null), [gainOf]
  /// reads a track's ReplayGain values, [replayGainMode] is the leveling
  /// Settings picked, and [loadPosition] and [savePosition] read and store
  /// a long file's resume position, and [longAudioSpeed] and
  /// [setLongAudioSpeed] read and keep the speed long audio plays at on this
  /// device, [volume] and [setVolumeLevel] read and keep the volume level on
  /// this device (#6087), [equalizer] is the equalizer Settings holds for the
  /// account (#4766), [engine] makes the audio engine, and [speaker] is the display
  /// kiosk's Bluetooth speaker (#5466); a test passes its own of each.
  MusicPlayerController({
    PlayQueueController? queue,
    NowPlayingReporter Function(String? serial, String relPath)?
    nowPlayingReporter,
    PlayHistoryReporter Function(String? serial, String relPath)?
    playHistoryReporter,
    Uri Function(String relPath, {String? serial})? mediaUrl,
    bool Function()? canAutoplay,
    Stream<FileEvent>? events,
    MediaSession? mediaSession,
    Future<MusicGain?> Function(MusicTrack track)? gainOf,
    ValueListenable<ReplayGainMode>? replayGainMode,
    LoadPlayback loadPosition = PlaybackPositionService.get,
    SavePlayback savePosition = PlaybackPositionService.save,
    ValueListenable<double>? longAudioSpeed,
    Future<void> Function(double speed)? setLongAudioSpeed,
    ValueListenable<double>? volume,
    Future<void> Function(double volume)? setVolumeLevel,
    ValueListenable<EqualizerSettings>? equalizer,
    MusicEngine Function()? engine,
    KioskSpeaker? speaker,
  }) : _events = events,
       _speaker = speaker ?? createKioskSpeaker(),
       _equalizer = equalizer ?? AppSettings.instance.musicEqualizer,
       _longAudioSpeed = longAudioSpeed ?? AppSettings.instance.longAudioSpeed,
       _setLongAudioSpeed =
           setLongAudioSpeed ?? AppSettings.instance.setLongAudioSpeed,
       _volume = volume ?? AppSettings.instance.musicVolume,
       _setVolumeLevel = setVolumeLevel ?? AppSettings.instance.setMusicVolume,
       _loadPosition = loadPosition,
       _savePosition = savePosition,
       _session = mediaSession ?? MediaSessionCoordinator.instance.join(),
       _gainOf = gainOf ?? _defaultGainOf,
       _replayGainMode = replayGainMode ?? AppSettings.instance.replayGainMode,
       queue = queue ?? PlayQueueController.instance,
       _reporter = nowPlayingReporter ?? _defaultReporter,
       _historyReporter = playHistoryReporter ?? _defaultHistoryReporter,
       _mediaUrl = mediaUrl ?? FilesService.constructMediaUrl,
       _canAutoplay = canAutoplay ?? canAutoplayMedia,
       _newEngine = engine ?? MusicEngine.new {
    this.queue.addListener(_onQueueChanged);
    _replayGainMode.addListener(_onReplayGainModeChanged);
    _longAudioSpeed.addListener(_onLongAudioSpeedChanged);
    _volume.addListener(_onVolumeChanged);
    _equalizer.addListener(_onEqualizerChanged);
    _speakerOutput = _speaker.output.value;
    _speaker.output.addListener(_onSpeakerChanged);
  }

  /// The app's one player.
  static final instance = MusicPlayerController();

  static NowPlayingReporter _defaultReporter(String? serial, String relPath) =>
      NowPlayingReporter(serial: serial, relPath: relPath);

  static PlayHistoryReporter _defaultHistoryReporter(
    String? serial,
    String relPath,
  ) => PlayHistoryReporter(serial: serial, relPath: relPath);

  static Future<MusicGain?> _defaultGainOf(MusicTrack track) =>
      MusicService.gain(
        relPath: track.relPath,
        serial: track.serial.isEmpty ? null : track.serial,
      );

  /// How long a track's ReplayGain values may take to read before it starts
  /// playing without them; they apply when they do arrive.
  static const gainWait = Duration(seconds: 2);

  /// Previous within this far of a track's start goes to the track before;
  /// past it, back to this track's start.
  static const restartAfter = Duration(seconds: 3);

  /// How long a file has to be for its position to be remembered: past any
  /// song, short of a chapter of an audiobook.
  static const resumeFrom = Duration(minutes: 20);

  /// How long the stored position may take to read before a long file
  /// starts from the top instead.
  static const resumeWait = Duration(seconds: 2);

  /// How far back and forward music's ten-second seek goes.
  static const musicSeekBy = Duration(seconds: 10);

  /// How far back and forward long audio's skip buttons go.
  static const skipBackBy = Duration(seconds: 15);
  static const skipForwardBy = Duration(seconds: 30);

  /// The speeds long audio offers, slowest first.
  static const longAudioSpeeds = [
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
    2.5,
    3.0,
  ];

  /// The speeds music offers, slowest first.
  static const musicSpeeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

  /// Whether [track], [duration] long, picks up where it stopped: an `.m4b`
  /// audiobook whatever its length, else anything [resumeFrom] or longer.
  static bool remembersPosition(MusicTrack track, Duration duration) =>
      duration >= resumeFrom || track.relPath.toLowerCase().endsWith('.m4b');

  /// The queue this plays.
  final PlayQueueController queue;
  final NowPlayingReporter Function(String? serial, String relPath) _reporter;
  final PlayHistoryReporter Function(String? serial, String relPath)
  _historyReporter;
  final Uri Function(String relPath, {String? serial}) _mediaUrl;
  final bool Function() _canAutoplay;
  final Stream<FileEvent>? _events;
  final MediaSession _session;
  final Future<MusicGain?> Function(MusicTrack track) _gainOf;
  final ValueListenable<ReplayGainMode> _replayGainMode;
  final ValueListenable<double> _volume;
  final Future<void> Function(double volume) _setVolumeLevel;
  final LoadPlayback _loadPosition;
  final SavePlayback _savePosition;
  final ValueListenable<double> _longAudioSpeed;
  final Future<void> Function(double speed) _setLongAudioSpeed;
  final ValueListenable<EqualizerSettings> _equalizer;
  final MusicEngine Function() _newEngine;
  final KioskSpeaker _speaker;

  /// The speaker output last seen, to tell a disconnect from a reconnect.
  late SpeakerOutput _speakerOutput;
  StreamSubscription<FileEvent>? _commands;

  /// How much playing time the sleep timer has left, while it counts down.
  Duration? _sleepLeft;
  Timer? _sleepTick;

  /// The position in the loaded track the sleep timer pauses at, while it
  /// waits for the end of a chapter.
  Duration? _sleepAt;

  /// Keeps the loaded track's (or active audiobook's) position while it is a
  /// long one.
  VideoPlaybackController? _resume;

  /// Active audiobook manifest when playing an audiobook (single-file or
  /// multi-file folder), kept across chapter-file transitions (#4932).
  AudiobookManifest? _audiobook;

  /// The engine, made the first time a track plays.
  MusicEngine? _engine;
  StreamSubscription<void>? _advances;

  /// Whether [_engine] holds [_loaded], ready to play.
  bool _ready = false;
  NowPlayingReporter? _nowPlaying;
  PlayHistoryReporter? _playHistory;

  /// The track [_engine] is for, while one is loading, loaded or failed.
  MusicTrack? _loaded;

  /// The queue entry id matching [_loaded], so duplicate tracks and live
  /// queue edits are distinguished unambiguously (#3000).
  int? _loadedEntryId;

  /// The track [_engine] was given to play straight after [_loaded].
  MusicTrack? _next;

  /// The queue entry id matching [_next].
  int? _nextEntryId;

  /// The read of [_next]'s ReplayGain values, started early.
  (MusicTrack, Future<MusicGain?>)? _nextGain;
  bool _loading = false;

  /// Whether the track loading plays once it has, which a [pause] takes back.
  bool _playsOnceLoaded = true;
  String? _error;

  /// The ReplayGain values read for [_gainTrack], which is null until they
  /// have been: they are read only while leveling is on.
  MusicGain? _gain;
  MusicTrack? _gainTrack;
  bool _muted = false;

  /// Counts loads, so a load overtaken by a later one gives up.
  int _loads = 0;

  /// Whether this track's end has been handled; the player says it ended
  /// more than once.
  bool _ended = false;

  int _views = 0;
  bool _started = false;
  bool _disposed = false;

  /// The track playing or ready to play: the queue's, which after a restart
  /// is loaded only when the user presses play.
  MusicTrack? get track => queue.current;

  /// The engine playing [track], null until it has loaded.
  MusicEngine? get player => _ready ? _engine : null;

  /// Whether [track] is loading.
  bool get loading => _loading;

  /// Why [track] could not play, ready for a user to read; null otherwise.
  String? get error => _error;

  /// Whether the player is muted, which a volume level of 0 also reads as.
  bool get muted => _muted || volume == 0;

  /// The volume level on this device, 0 to 1, on top of the leveling. Mute
  /// keeps it.
  double get volume => _volume.value;

  /// How far [volumeUp] and [volumeDown] move [volume].
  static const volumeStep = 0.1;

  /// The level unmuting goes to when [volume] is 0.
  static const unmuteVolume = 0.5;

  /// Whether [track] is playing now.
  bool get isPlaying => player?.value.playing ?? false;

  /// The active audiobook manifest when playing an audiobook, null otherwise.
  AudiobookManifest? get audiobook => _audiobook;

  /// Index of the loaded track within [audiobook], or -1 when not playing one.
  int get audiobookTrackIndex {
    final book = _audiobook;
    final loaded = _loaded;
    if (book == null || loaded == null || loaded.serial != book.deviceSerial) {
      return -1;
    }
    return book.trackIndexOf(loaded.relPath);
  }

  bool _isAudiobookTrack(MusicTrack track) {
    final book = _audiobook;
    return book != null &&
        track.serial == book.deviceSerial &&
        book.trackIndexOf(track.relPath) >= 0;
  }

  /// Aggregate playback position across the active [audiobook], or the current
  /// track's position otherwise.
  Duration get bookPosition {
    final pos = player?.value.position ?? Duration.zero;
    final book = _audiobook;
    final idx = audiobookTrackIndex;
    if (book == null || idx < 0) return pos;
    return book.bookPositionFor(idx, pos);
  }

  /// Total duration of the active [audiobook], or the current track's duration
  /// otherwise.
  Duration get bookDuration {
    final book = _audiobook;
    if (book != null && book.duration > Duration.zero) return book.duration;
    return player?.value.duration ?? Duration.zero;
  }

  /// How far through [track] (or [audiobook]) playback is, from 0 to 1; 0
  /// until it loads.
  double get progress {
    final book = _audiobook;
    if (book != null && book.duration > Duration.zero) {
      return (bookPosition.inMilliseconds / book.duration.inMilliseconds).clamp(
        0.0,
        1.0,
      );
    }
    final value = player?.value;
    final ms = value?.duration.inMilliseconds ?? 0;
    return ms > 0 ? (value!.position.inMilliseconds / ms).clamp(0.0, 1.0) : 0;
  }

  /// Whether [track] is long audio, an audiobook or a long recording, which
  /// resumes, keeps its own speed and has the audiobook controls. False
  /// until it has loaded.
  bool get isLongAudio => _resume != null || _audiobook != null;

  /// The speed [track] plays at.
  double get speed => player?.value.speed ?? 1.0;

  /// The speeds [track] offers.
  List<double> get speeds => isLongAudio ? longAudioSpeeds : musicSpeeds;

  /// Whether the sleep timer is set.
  bool get sleepTimerOn => _sleepLeft != null || _sleepAt != null;

  /// How long until the sleep timer pauses playback, at the speed playing;
  /// null while it is off.
  Duration? get sleepRemaining {
    final at = _sleepAt;
    if (at == null) return _sleepLeft;
    final current = _audiobook != null
        ? bookPosition
        : (player?.value.position ?? Duration.zero);
    final left = at - current;
    return left.isNegative ? Duration.zero : left * (1 / speed);
  }

  /// Whether the full player is on screen, where the mini bar would only
  /// repeat it.
  bool get isViewOpen => _views > 0;

  /// Restores the queue saved on this device and stops whenever the app's
  /// sign-in changes. Called once, when the app starts.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    final settings = AppSettings.instance;
    settings.activeHostNotifier.addListener(_onSignInChanged);
    settings.sessionTokenNotifier.addListener(_onSignInChanged);
    _commands = (_events ?? EventsService.instance.events).listen(_onEvent);
    _session.bind(
      MediaSessionActions(
        play: play,
        pause: pause,
        next: next,
        previous: previous,
        seekTo: seekTo,
        seekBackward: skipBack,
        seekForward: skipForward,
        seekBackwardBy: skipBackBy,
        seekForwardBy: skipForwardBy,
      ),
    );
    await queue.restore();
  }

  /// Plays, pauses or skips when a photo frame asks, if it asks about the
  /// track loaded here; a command for another track, another device's or one
  /// this player moved on from, is left alone.
  void _onEvent(FileEvent event) {
    // An admin testing the display kiosk's speaker from Settings (#5466).
    if (event.kind == 'bluetooth_chime') {
      if (_speaker.output.value != SpeakerOutput.unguarded) {
        unawaited(_speaker.chime());
      }
      return;
    }
    final command = MusicCommand.fromEvent(event.kind, event.data);
    final track = _loaded;
    if (command == null ||
        track == null ||
        !command.isFor(serial: track.serial, relPath: track.relPath)) {
      return;
    }
    switch (command.action) {
      case MusicCommandAction.toggle:
        if (_ready) togglePlay();
      case MusicCommandAction.next:
        if (queue.hasNext) next();
    }
  }

  void _onSignInChanged() => queue.checkSignIn();

  void _onQueueChanged() {
    // The queue was dropped for another sign-in, or emptied: nothing plays.
    if (queue.current == null && _loaded != null) {
      unawaited(stop());
      return;
    }
    // A shuffle, or a track queued after this one, changes whether it plays
    // as part of its album, and with it automatic leveling.
    unawaited(_applyVolume());
    // A track queued, removed or reordered can change what plays next.
    _queueNext();
    notifyListeners();
  }

  /// Plays the file the full player was opened on at [url], named [name]:
  /// as part of the queue when the queue is already on it, else as a queue
  /// of one, ahead of the tracks queued by hand. A file already playing
  /// plays on.
  void open(Uri url, String name) {
    final params = url.queryParameters;
    final relPath =
        params['filePath'] ?? DemoLibrary.pathForMediaUrl(url) ?? '';
    final serial = params['serial'] ?? '';
    final candidate = MusicTrack(relPath: relPath, serial: serial, title: name);
    if (!_isAudiobookTrack(candidate)) {
      _audiobook = null;
    }
    if (!queue.isCurrent(relPath, serial)) {
      queue.playOne(candidate);
    }
    final track = queue.current!;
    if (!identical(track, _loaded)) _play(track, url: url);
  }

  /// Opens a single-file or multi-file folder audiobook described by
  /// [manifest], restoring its account-level resume position across files and
  /// queueing every chapter file in deterministic order (#4932).
  Future<void> openAudiobook(AudiobookManifest manifest) async {
    if (manifest.tracks.isEmpty) {
      _error = Errors.unsupportedAudioFormat;
      _loading = false;
      notifyListeners();
      return;
    }
    final existing = _audiobook;
    if (existing != null &&
        existing.relPath == manifest.relPath &&
        existing.deviceSerial == manifest.deviceSerial &&
        _loaded != null &&
        manifest.trackIndexOf(_loaded!.relPath) >= 0) {
      _audiobook = manifest;
      notifyListeners();
      return;
    }
    final load = ++_loads;
    unawaited(_resume?.flush());
    _resume?.dispose();
    _resume = null;
    _audiobook = null;
    _ready = false;
    _loading = true;
    _playsOnceLoaded = true;
    _error = null;
    notifyListeners();

    final resume = VideoPlaybackController(
      relPath: manifest.relPath,
      serial: manifest.serialOrNull,
      load: _loadPosition,
      save: _savePosition,
    );
    final saved = await resume.load().timeout(
      resumeWait,
      onTimeout: () => null,
    );
    if (load != _loads || _disposed) {
      resume.dispose();
      return;
    }
    final target =
        saved != null &&
            saved > Duration.zero &&
            (manifest.duration == Duration.zero || saved < manifest.duration)
        ? manifest.locate(saved)
        : (trackIndex: 0, position: Duration.zero);
    _audiobook = manifest;
    _resume = resume;
    final tracks = manifest.toQueueTracks();
    queue.playOrdered(tracks, startAt: target.trackIndex);
    final track = queue.current!;
    // A pause while the place was being read still counts.
    final plays = _playsOnceLoaded;
    final playing = _play(track, initialPosition: target.position);
    _playsOnceLoaded = plays;
    await playing;
  }

  /// Seeks the active [audiobook] to aggregate [position], switching chapter
  /// files seamlessly when [position] falls in another file (#4932).
  Future<void> seekAudiobook(Duration position) async {
    final book = _audiobook;
    if (book == null) {
      seekTo(position);
      return;
    }
    final clamped = position.isNegative
        ? Duration.zero
        : (book.duration > Duration.zero && position > book.duration
              ? book.duration
              : position);
    final target = book.locate(clamped);
    final currentIdx = audiobookTrackIndex;
    if (target.trackIndex == currentIdx && player != null) {
      await player!.seekTo(target.position);
      return;
    }
    final track = queue.jumpToContext(target.trackIndex);
    if (track == null) return;
    await _play(track, initialPosition: target.position);
  }

  /// The file at [relPath] on drive [serial] (empty for the internal one)
  /// was renamed to [newRelPath] (#4930). The queue follows it, and when it
  /// is the file playing it loads again from its new name, from where it
  /// was and only playing if it was: the old name no longer serves it.
  Future<void> renamed({
    required String serial,
    required String relPath,
    required String newRelPath,
  }) async {
    final wasCurrent = queue.isCurrent(relPath, serial);
    final value = this.player?.value;
    queue.renamed(serial: serial, relPath: relPath, newRelPath: newRelPath);
    final track = queue.current;
    if (!wasCurrent || track == null) return;
    await _play(track);
    final player = this.player;
    if (player == null || !identical(track, _loaded)) return;
    try {
      if (value != null && value.position > Duration.zero) {
        await player.seekTo(value.position);
      }
      if (value != null && !value.playing) await player.pause();
    } catch (_) {
      // A player released meanwhile has nowhere to seek.
    }
  }

  /// The full player opens its track while its page is being built, when a
  /// widget above it, such as the mini bar, cannot be marked to build again: a
  /// release build marks it and then never builds it (#5743). It is told
  /// after the frame instead.
  @override
  void notifyListeners() {
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      super.notifyListeners();
      return;
    }
    scheduler.addPostFrameCallback((_) {
      if (!_disposed) super.notifyListeners();
    });
  }

  /// Opens the full player, shown over the mini bar. [closeView] undoes it.
  void openView() {
    _views++;
    notifyListeners();
  }

  /// The full player has closed. It is told after its last frame, which
  /// can come after a test has let this go.
  void closeView() {
    if (_disposed) return;
    _views--;
    notifyListeners();
  }

  /// Pauses [track], or plays it, loading it first when nothing is loaded,
  /// as after a restart or a track that failed.
  void togglePlay() {
    final player = this.player;
    final track = queue.current;
    if (player != null) {
      unawaited(player.value.playing ? player.pause() : _start(player));
    } else if (_loading) {
      _playsOnceLoaded = true;
    } else if (track != null) {
      _play(track);
    }
  }

  /// Plays [track], loading it first when nothing is loaded; a track already
  /// playing plays on.
  void play() {
    if (!isPlaying) togglePlay();
  }

  /// Pauses [track] if it is playing, and keeps one still loading from
  /// starting.
  void pause() {
    _playsOnceLoaded = false;
    if (isPlaying) unawaited(player!.pause());
  }

  /// Moves playback to [position] in [track], once it has loaded.
  void seekTo(Duration position) {
    unawaited(player?.seekTo(position));
  }

  /// Moves playback [skipBackBy] back, no further than the start.
  void skipBack() => _seekBy(-skipBackBy);

  /// Moves playback [skipForwardBy] on, no further than the end.
  void skipForward() => _seekBy(skipForwardBy);

  /// Moves playback back by [skipBackBy] for long audio or [musicSeekBy] for
  /// music, no further than the start.
  void seekBack() => _seekBy(-(isLongAudio ? skipBackBy : musicSeekBy));

  /// Moves playback forward by [skipForwardBy] for long audio or [musicSeekBy]
  /// for music, no further than the end.
  void seekForward() => _seekBy(isLongAudio ? skipForwardBy : musicSeekBy);

  void _seekBy(Duration delta) {
    if (_audiobook != null && _audiobook!.isFolder) {
      unawaited(seekAudiobook(bookPosition + delta));
      return;
    }
    final value = player?.value;
    if (value == null) return;
    final target = value.position + delta;
    seekTo(
      target.isNegative
          ? Duration.zero
          : target > value.duration
          ? value.duration
          : target,
    );
  }

  /// Plays [track] at [speed]. Long audio keeps it on this device for every
  /// long file; music keeps it only until the next track.
  void setSpeed(double speed) {
    if (isLongAudio) {
      unawaited(_setLongAudioSpeed(speed));
    } else {
      unawaited(_applySpeed(speed));
    }
  }

  void _onLongAudioSpeedChanged() {
    if (isLongAudio) unawaited(_applySpeed(_longAudioSpeed.value));
  }

  Future<void> _applySpeed(double speed) async {
    final player = this.player;
    if (player == null || player.value.speed == speed) return;
    try {
      await player.setSpeed(speed);
    } catch (_) {
      // A player released meanwhile has no speed to set.
    }
    if (!_disposed) notifyListeners();
  }

  /// Pauses playback once it has played for [after], counting only while it
  /// plays, in place of any timer set before.
  void sleepAfter(Duration after) {
    _cancelSleep();
    _sleepLeft = after;
    _sleepTick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!isPlaying) return;
      final left = _sleepLeft! - const Duration(seconds: 1);
      if (left > Duration.zero) {
        _sleepLeft = left;
        notifyListeners();
      } else {
        _cancelSleep();
        pause();
        notifyListeners();
      }
    });
    _queueNext();
    notifyListeners();
  }

  /// Pauses playback when it reaches [position] in [track], the end of the
  /// chapter playing, in place of any timer set before. Moving on to another
  /// track turns it off.
  void sleepAt(Duration position) {
    _cancelSleep();
    _sleepAt = position;
    _queueNext();
    notifyListeners();
  }

  /// Turns the sleep timer off.
  void cancelSleep() {
    _cancelSleep();
    _queueNext();
    notifyListeners();
  }

  void _cancelSleep() {
    _sleepTick?.cancel();
    _sleepTick = null;
    _sleepLeft = null;
    _sleepAt = null;
  }

  /// Mutes the player, or unmutes it back to its level. Unmuting at a level
  /// of 0 goes to [unmuteVolume], so it is heard.
  void toggleMute() {
    if (muted && volume == 0) {
      setVolume(unmuteVolume);
      return;
    }
    _muted = !_muted;
    notifyListeners();
    unawaited(_applyVolume());
  }

  /// Sets [volume] to [level], kept within 0 to 1 on this device, and
  /// unmutes.
  void setVolume(double level) {
    _muted = false;
    notifyListeners();
    unawaited(_setVolumeLevel(level.isFinite ? level.clamp(0.0, 1.0) : 1.0));
    unawaited(_applyVolume());
  }

  /// Turns [volume] up a [volumeStep], unmuting.
  void volumeUp() => setVolume(_stepped(1));

  /// Turns [volume] down a [volumeStep], unmuting; at 0 it reads as muted.
  void volumeDown() => setVolume(_stepped(-1));

  /// [volume] moved [steps] steps, on a whole step so it never drifts.
  double _stepped(int steps) =>
      ((volume / volumeStep).round() + steps) * volumeStep;

  void _onVolumeChanged() {
    if (_disposed) return;
    notifyListeners();
    unawaited(_applyVolume());
  }

  /// Moves on to the queue's next track. At the end of a track repeating
  /// one, plays it again; at the end of the queue, stays.
  void next({bool ended = false}) {
    final track = queue.next(ended: ended);
    if (track == null) return;
    final player = this.player;
    if (ended && queue.repeat == MusicRepeatMode.one && player != null) {
      // Pause, then seek back, then play, each after the one before, so the
      // play-history reset follows the seek and nothing races the engine's
      // own handling of the end.
      final load = _loads;
      player.pause().then((_) {
        if (load != _loads) return;
        player.seekTo(Duration.zero).then((_) {
          if (load != _loads) return;
          _playHistory?.reset();
          unawaited(_start(player));
        });
      });
      return;
    }
    _play(track);
  }

  /// Goes back to this track's start, or, near it, to the track before.
  void previous() {
    final player = this.player;
    final track = player != null && player.value.position > restartAfter
        ? null
        : queue.previous();
    if (track == null) {
      player?.seekTo(Duration.zero);
    } else {
      _play(track);
    }
  }

  /// Syncs the player to [queue]'s current entry after an interactive queue
  /// sheet action (tap to jump or undo). If the current entry did not change,
  /// playback continues uninterrupted without reloading audio (#3000).
  void playQueueCurrent() {
    final entry = queue.currentEntry;
    if (entry == null) return;
    if (entry.entryId == _loadedEntryId && identical(entry.track, _loaded)) {
      return;
    }
    _play(entry.track);
  }

  /// Stops playback and empties the queue, as closing the mini bar does. A
  /// long file's position is saved first.
  Future<void> close() async {
    unawaited(_resume?.flush());
    await stop();
    queue.clear();
  }

  /// Stops playback and clears the report. The queue stays. A long file's
  /// position is not saved here: [stop] is also how a change of sign-in
  /// ends playback, and the save would go out as the next account.
  Future<void> stop() async {
    _loads++;
    _cancelSleep();
    _audiobook = null;
    _releasePlayer();
    unawaited(_engine?.unload());
    _loaded = null;
    _loadedEntryId = null;
    _next = null;
    _nextEntryId = null;
    _nextGain = null;
    _loading = false;
    _error = null;
    _playHistory?.stop();
    _playHistory = null;
    final nowPlaying = _nowPlaying;
    _nowPlaying = null;
    _session.clear();
    notifyListeners();
    await nowPlaying?.stop();
  }

  /// Pauses at once when the display kiosk's speaker goes away, rather than
  /// play to nobody (#5466). A speaker coming back does not resume: someone
  /// presses play.
  void _onSpeakerChanged() {
    final was = _speakerOutput;
    _speakerOutput = _speaker.output.value;
    if (was != SpeakerOutput.connected ||
        _speakerOutput == SpeakerOutput.connected) {
      return;
    }
    unawaited(_engine?.pause());
    if (_loaded != null) {
      _error = Errors.speakerDisconnected;
      notifyListeners();
    }
  }

  /// Lets go of the loaded track's resume keeper; the engine stays, for the
  /// next track.
  void _releasePlayer() {
    _resume?.dispose();
    _resume = null;
    _ready = false;
  }

  /// Plays [track] from [url], or the URL it plays from, in place of the
  /// track before. When [initialPosition] is non-zero, seeks there once loaded.
  Future<void> _play(
    MusicTrack track, {
    Uri? url,
    Duration? initialPosition,
  }) async {
    final load = ++_loads;
    final switched = _switchTo(track);
    // Loading drops whatever the engine had queued.
    _next = null;
    _nextEntryId = null;
    _ready = false;
    _loading = true;
    _playsOnceLoaded = true;
    notifyListeners();
    final gainRead = _readGain(track);

    final engine = _engine ??= _makeEngine();
    try {
      await engine.load(url ?? _urlOf(track));
    } catch (e) {
      if (load != _loads) return;
      // A track the queue moved on to is what is playing now, even though it
      // cannot: the report says so, rather than the track before.
      if (switched) {
        _nowPlaying?.update(
          position: Duration.zero,
          duration: Duration.zero,
          playing: false,
        );
      }
      _loading = false;
      // If the Quark answered 404 or 401, say that rather than blame the
      // format.
      _error =
          (e is MusicLoadException ? e.userMessage : null) ??
          Errors.unsupportedAudioFormat;
      notifyListeners();
      return;
    }
    if (load != _loads) return;
    if (!await _settle(
      track,
      engine,
      load,
      gainRead: gainRead,
      initialPosition: initialPosition,
    )) {
      return;
    }

    // A play() the browser blocks for lack of a user gesture leaves the
    // track paused (#2002). Start playback only when the browser will allow
    // it.
    if (_playsOnceLoaded && _canAutoplay()) await _start(engine);
  }

  MusicEngine _makeEngine() {
    final engine = _newEngine()..addListener(_onEngineValue);
    unawaited(engine.setEqualizer(_equalizer.value));
    _advances = engine.advanced.listen((_) => _onAdvanced());
    return engine;
  }

  /// The engine moved on by itself to the track it was given to play next
  /// (#4804), already playing: the queue moves on with it, without loading
  /// it again. Should the queue have changed so that the track is no longer
  /// what comes next, the queue's track is loaded instead.
  void _onAdvanced() {
    final track = _next;
    final prefetchedEntryId = _nextEntryId;
    final engine = _engine;
    _next = null;
    _nextEntryId = null;
    if (track == null || engine == null || !_ready) return;
    final moved = queue.next(ended: true);
    final movedEntryId = queue.currentEntry?.entryId;
    final sameEntry = prefetchedEntryId != null && movedEntryId != null
        ? movedEntryId == prefetchedEntryId
        : identical(moved, track);
    if (!sameEntry) {
      if (moved != null) _play(moved);
      return;
    }
    final load = ++_loads;
    _switchTo(track);
    notifyListeners();
    unawaited(_settle(track, engine, load));
  }

  /// The URL [track] plays from.
  Uri _urlOf(MusicTrack track) => _mediaUrl(
    track.relPath,
    serial: track.serial.isEmpty ? null : track.serial,
  );

  /// Points the reports, the system session and the track's own state at
  /// [track], in place of the track before; true when there was one.
  bool _switchTo(MusicTrack track) {
    final serial = track.serial.isEmpty ? null : track.serial;
    final switched = _nowPlaying != null;
    if (switched) {
      _nowPlaying!.switchTo(serial: serial, relPath: track.relPath);
    } else {
      _nowPlaying = _reporter(serial, track.relPath);
    }
    final history = _playHistory;
    if (history != null) {
      history.switchTo(serial: serial, relPath: track.relPath);
    } else {
      _playHistory = _historyReporter(serial, track.relPath);
    }
    final keepBook = _isAudiobookTrack(track);
    // Moving on from a long file keeps where it got to. Within an audiobook,
    // keep the shared book-level resume controller alive across files (#4932).
    unawaited(_resume?.flush());
    if (!keepBook) {
      _audiobook = null;
      _resume?.dispose();
      _resume = null;
    }
    _loaded = track;
    _loadedEntryId = queue.currentEntry?.entryId;
    _error = null;
    _ended = false;
    // A chapter's end is a position in the track before, unless it lies ahead
    // in the same audiobook.
    if (!keepBook || (_sleepAt != null && _sleepAt! <= bookPosition)) {
      _sleepAt = null;
    }
    _session.update(
      item: _sessionItem(track),
      playing: false,
      position: Duration.zero,
      duration: Duration.zero,
    );
    return switched;
  }

  /// Gets [track], loaded in [engine], ready: waits for its leveling, so a
  /// loud track does not start loud, and for where a long file stopped, so
  /// it does not start at the top, then queues the track after it. False
  /// when load [load] was overtaken meanwhile. [gainRead] is the read of
  /// its leveling already under way, if one is.
  Future<bool> _settle(
    MusicTrack track,
    MusicEngine engine,
    int load, {
    Future<void>? gainRead,
    Duration? initialPosition,
  }) async {
    if (_isAudiobookTrack(track) && _resume != null) {
      await (gainRead ?? _readGain(track));
      if (load != _loads) return false;
      if (initialPosition != null && initialPosition > Duration.zero) {
        final duration = engine.value.duration;
        if (duration == Duration.zero || initialPosition < duration) {
          try {
            await engine.seekTo(initialPosition);
          } catch (_) {
            // A player released meanwhile has nowhere to seek.
          }
        }
      }
      if (load != _loads) return false;
      _ready = true;
      _loading = false;
      notifyListeners();
      await _applyVolume();
      await _applySpeed(_longAudioSpeed.value);
      _queueNext();
      return true;
    }
    final (_, resume) = await (
      gainRead ?? _readGain(track),
      _resumeAt(track, engine),
    ).wait;
    if (load != _loads) {
      resume?.dispose();
      return false;
    }
    _resume = resume;
    _ready = true;
    _loading = false;
    notifyListeners();
    await _applyVolume();
    if (resume != null) await _applySpeed(_longAudioSpeed.value);
    _queueNext();
    return true;
  }

  /// Gives the engine the track to play straight after this one, without a
  /// gap where the platform can (#4804): the queue's next, unless the sleep
  /// timer waits for a chapter's end, where playback stops instead. Its
  /// ReplayGain values are read now, so they are there when it starts.
  void _queueNext() {
    final engine = _engine;
    if (!_ready || engine == null || _disposed) return;
    final nextEntry = _sleepAt == null ? queue.upNextEntry : null;
    final next = nextEntry?.track;
    final nextId = nextEntry?.entryId;
    if (nextId == _nextEntryId && identical(next, _next)) return;
    _next = next;
    _nextEntryId = nextId;
    if (next != null &&
        _replayGainMode.value != ReplayGainMode.off &&
        !identical(_nextGain?.$1, next)) {
      _nextGain = (next, _fetchGain(next));
    }
    unawaited(engine.setNext(next == null ? null : _urlOf(next)));
  }

  /// Plays [engine]'s track; one the platform refuses to start stays
  /// paused.
  Future<void> _start(MusicEngine engine) async {
    // A display kiosk with no speaker has nothing to play through (#5466).
    if (_speaker.output.value == SpeakerOutput.none) {
      _error = Errors.noSpeaker;
      notifyListeners();
      return;
    }
    if (_error == Errors.noSpeaker || _error == Errors.speakerDisconnected) {
      _error = null;
      notifyListeners();
    }
    try {
      await engine.play();
    } catch (_) {
      // A browser that blocks playback without a press, or a native player
      // that refuses to start, leaves the audio paused.
    }
  }

  /// Reads where [track] stopped when it is long enough to remember, and
  /// seeks [engine] there; returns what keeps its position from now on, null
  /// for a track too short. A read that fails or takes longer than
  /// [resumeWait] starts it from the top.
  Future<VideoPlaybackController?> _resumeAt(
    MusicTrack track,
    MusicEngine engine,
  ) async {
    final duration = engine.value.duration;
    if (!remembersPosition(track, duration)) return null;
    final resume = VideoPlaybackController(
      relPath: track.relPath,
      serial: track.serial.isEmpty ? null : track.serial,
      load: _loadPosition,
      save: _savePosition,
    );
    final at = await resume.load().timeout(resumeWait, onTimeout: () => null);
    if (at != null && at < duration) {
      try {
        await engine.seekTo(at);
      } catch (_) {
        // A player released meanwhile has nowhere to seek.
      }
    }
    return resume;
  }

  /// Reads [track]'s ReplayGain values while leveling is on, unless they
  /// have been already. A read that fails or takes too long leaves the track
  /// unleveled; one that arrives late still applies.
  Future<void> _readGain(MusicTrack track) async {
    if (_replayGainMode.value == ReplayGainMode.off ||
        identical(_gainTrack, track)) {
      return;
    }
    final early = _nextGain;
    final read = early != null && identical(early.$1, track)
        ? early.$2
        : _fetchGain(track);
    final gain = await read.timeout(
      gainWait,
      onTimeout: () {
        unawaited(read.then((gain) => _gotGain(track, gain)));
        return null;
      },
    );
    _gotGain(track, gain);
  }

  /// Reads [track]'s ReplayGain values; null when the read fails.
  Future<MusicGain?> _fetchGain(MusicTrack track) =>
      _gainOf(track).then<MusicGain?>(
        (gain) => gain,
        onError: (Object e) {
          debugPrint('[music_player_controller.dart] gain read error: $e');
          return null;
        },
      );

  void _gotGain(MusicTrack track, MusicGain? gain) {
    if (!identical(track, _loaded) || _disposed) return;
    if (gain == null && identical(_gainTrack, track)) return;
    _gain = gain;
    _gainTrack = track;
    unawaited(_applyVolume());
  }

  /// Sets the player's volume: none when muted, else the [volume] level of
  /// [track]'s leveled volume.
  Future<void> _applyVolume() async {
    final player = this.player;
    final track = _loaded;
    if (player == null || track == null || !identical(track, queue.current)) {
      return;
    }
    final volume = muted
        ? 0.0
        : this.volume *
              replayGainVolume(
                mode: _replayGainMode.value,
                gain: identical(_gainTrack, track) ? _gain : null,
                playingAlbum: queue.playingAlbum,
              );
    await player.setVolume(volume);
  }

  void _onReplayGainModeChanged() {
    final track = _loaded;
    if (track == null) return;
    unawaited(_readGain(track).then((_) => _applyVolume()));
  }

  /// Gives the engine the equalizer as Settings changes it, which then
  /// applies to the track playing at once.
  void _onEqualizerChanged() {
    unawaited(_engine?.setEqualizer(_equalizer.value));
  }

  /// [track] as the system's now-playing session shows it.
  static MediaSessionItem _sessionItem(MusicTrack track) => MediaSessionItem(
    id: '${track.serial}:${track.relPath}',
    title: track.title,
    artist: track.artist,
    album: track.album,
    genre: track.genre,
    duration: Duration(milliseconds: track.durationMs),
    coverPath: track.hasCover ? track.relPath : '',
    coverSerial: track.serial,
  );

  void _onEngineValue() {
    final value = player?.value;
    final track = _loaded;
    if (value == null || track == null) return;
    _session.update(
      item: _sessionItem(track),
      playing: value.playing,
      position: value.position,
      duration: value.duration,
      speed: value.speed,
      skips: isLongAudio,
    );
    _nowPlaying?.update(
      position: value.position,
      duration: value.duration,
      playing: value.playing,
    );
    _playHistory?.update(
      position: value.position,
      duration: value.duration,
      playing: value.playing,
      completed: value.completed,
    );
    final book = _audiobook;
    final bookIdx = audiobookTrackIndex;
    if (book != null && bookIdx >= 0) {
      final totalDuration = bookDuration;
      final aggregatePos =
          value.completed &&
              bookIdx == book.tracks.length - 1 &&
              totalDuration > Duration.zero
          ? totalDuration
          : book.bookPositionFor(bookIdx, value.position);
      unawaited(
        _resume?.report(aggregatePos, totalDuration, isPlaying: value.playing),
      );
    } else {
      unawaited(
        _resume?.report(
          value.position,
          value.duration,
          isPlaying: value.playing,
        ),
      );
    }
    final sleepAt = _sleepAt;
    // The player says it completed before its position reaches the end.
    final currentPos = book != null && bookIdx >= 0
        ? book.bookPositionFor(bookIdx, value.position)
        : value.position;
    final sleepReached =
        sleepAt != null &&
        (currentPos >= sleepAt ||
            (value.completed &&
                (book == null ||
                    bookIdx < 0 ||
                    bookIdx == book.tracks.length - 1 ||
                    book.tracks[bookIdx + 1].start >= sleepAt)));
    if (sleepReached) {
      // The end of the chapter: pause here, and at the end of the file stay
      // rather than move on.
      _sleepAt = null;
      _ended = _ended || value.completed;
      pause();
      _queueNext();
    }
    notifyListeners();
    if (!value.completed) {
      _ended = false;
    } else if (!_ended) {
      _ended = true;
      next(ended: true);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_commands?.cancel());
    queue.removeListener(_onQueueChanged);
    _replayGainMode.removeListener(_onReplayGainModeChanged);
    _volume.removeListener(_onVolumeChanged);
    _longAudioSpeed.removeListener(_onLongAudioSpeedChanged);
    _equalizer.removeListener(_onEqualizerChanged);
    _speaker.output.removeListener(_onSpeakerChanged);
    _cancelSleep();
    final settings = AppSettings.instance;
    settings.activeHostNotifier.removeListener(_onSignInChanged);
    settings.sessionTokenNotifier.removeListener(_onSignInChanged);
    _loads++;
    _releasePlayer();
    _engine?.removeListener(_onEngineValue);
    unawaited(_advances?.cancel());
    _engine?.dispose();
    _playHistory?.stop();
    unawaited(_nowPlaying?.stop());
    _session.clear();
    super.dispose();
  }
}
