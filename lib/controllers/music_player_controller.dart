// cspell:ignore unmuting unleveled

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/controllers/video_playback_controller.dart';
import 'package:quark/models/music_command.dart';
import 'package:quark/models/music_gain.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/local_media_proxy.dart';
import 'package:quark/services/media_session.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/services/now_playing_reporter.dart';
import 'package:quark/services/play_history_reporter.dart';
import 'package:quark/services/playback_position_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/media_autoplay.dart';
import 'package:quark/utils/replay_gain.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';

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
/// hardware media keys and the browser's media controls. Playback carries on
/// when the app goes to the background.
///
/// It levels each track's volume from the ReplayGain values in its tags in
/// the mode Settings picked (#4765), read when the track loads. The player
/// cannot go above full volume, so leveling only turns tracks down. Mute is
/// the player's, so it holds from track to track and unmuting goes back to
/// the leveled volume.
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
  /// null), [mediaSession] is the system's now-playing session, [gainOf]
  /// reads a track's ReplayGain values, [replayGainMode] is the leveling
  /// Settings picked, and [loadPosition] and [savePosition] read and store
  /// a long file's resume position, and [longAudioSpeed] and
  /// [setLongAudioSpeed] read and keep the speed long audio plays at on this
  /// device; a test passes its own of each.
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
  }) : _events = events,
       _longAudioSpeed = longAudioSpeed ?? AppSettings.instance.longAudioSpeed,
       _setLongAudioSpeed =
           setLongAudioSpeed ?? AppSettings.instance.setLongAudioSpeed,
       _loadPosition = loadPosition,
       _savePosition = savePosition,
       _session = mediaSession ?? MediaSession(),
       _gainOf = gainOf ?? _defaultGainOf,
       _replayGainMode = replayGainMode ?? AppSettings.instance.replayGainMode,
       queue = queue ?? PlayQueueController.instance,
       _reporter = nowPlayingReporter ?? _defaultReporter,
       _historyReporter = playHistoryReporter ?? _defaultHistoryReporter,
       _mediaUrl = mediaUrl ?? FilesService.constructMediaUrl,
       _canAutoplay = canAutoplay ?? canAutoplayMedia {
    this.queue.addListener(_onQueueChanged);
    _replayGainMode.addListener(_onReplayGainModeChanged);
    _longAudioSpeed.addListener(_onLongAudioSpeedChanged);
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
  final LoadPlayback _loadPosition;
  final SavePlayback _savePosition;
  final ValueListenable<double> _longAudioSpeed;
  final Future<void> Function(double speed) _setLongAudioSpeed;
  StreamSubscription<FileEvent>? _commands;

  /// How much playing time the sleep timer has left, while it counts down.
  Duration? _sleepLeft;
  Timer? _sleepTick;

  /// The position in the loaded track the sleep timer pauses at, while it
  /// waits for the end of a chapter.
  Duration? _sleepAt;

  /// Keeps the loaded track's position while it is a long one.
  VideoPlaybackController? _resume;

  VideoPlayerController? _player;
  LocalMediaProxy? _proxy;
  NowPlayingReporter? _nowPlaying;
  PlayHistoryReporter? _playHistory;

  /// The track [_player] is for, while one is loading, loaded or failed.
  MusicTrack? _loaded;
  bool _loading = false;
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

  /// The player of [track], null until it has loaded.
  VideoPlayerController? get player => _player;

  /// Whether [track] is loading.
  bool get loading => _loading;

  /// Why [track] could not play, ready for a user to read; null otherwise.
  String? get error => _error;

  /// Whether the player is muted.
  bool get muted => _muted;

  /// Whether [track] is playing now.
  bool get isPlaying => _player?.value.isPlaying ?? false;

  /// How far through [track] playback is, from 0 to 1; 0 until it loads.
  double get progress {
    final value = _player?.value;
    final ms = value?.duration.inMilliseconds ?? 0;
    return ms > 0 ? (value!.position.inMilliseconds / ms).clamp(0.0, 1.0) : 0;
  }

  /// Whether [track] is long audio, an audiobook or a long recording, which
  /// resumes, keeps its own speed and has the audiobook controls. False
  /// until it has loaded.
  bool get isLongAudio => _resume != null;

  /// The speed [track] plays at.
  double get speed => _player?.value.playbackSpeed ?? 1.0;

  /// The speeds [track] offers.
  List<double> get speeds => isLongAudio ? longAudioSpeeds : musicSpeeds;

  /// Whether the sleep timer is set.
  bool get sleepTimerOn => _sleepLeft != null || _sleepAt != null;

  /// How long until the sleep timer pauses playback, at the speed playing;
  /// null while it is off.
  Duration? get sleepRemaining {
    final at = _sleepAt;
    if (at == null) return _sleepLeft;
    final left = at - (_player?.value.position ?? Duration.zero);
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
      ),
    );
    await queue.restore();
  }

  /// Plays, pauses or skips when a photo frame asks, if it asks about the
  /// track loaded here; a command for another track, another device's or one
  /// this player moved on from, is left alone.
  void _onEvent(FileEvent event) {
    final command = MusicCommand.fromEvent(event.kind, event.data);
    final track = _loaded;
    if (command == null ||
        track == null ||
        !command.isFor(serial: track.serial, relPath: track.relPath)) {
      return;
    }
    switch (command.action) {
      case MusicCommandAction.toggle:
        if (_player != null) togglePlay();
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
    notifyListeners();
  }

  /// Plays the file the full player was opened on at [url], named [name]:
  /// as part of the queue when the queue is already on it, else as a queue
  /// of one, ahead of the tracks queued by hand. A file already playing
  /// plays on.
  void open(Uri url, String name) {
    final params = url.queryParameters;
    final relPath = params['filePath'] ?? '';
    final serial = params['serial'] ?? '';
    if (!queue.isCurrent(relPath, serial)) {
      queue.playOne(MusicTrack(relPath: relPath, serial: serial, title: name));
    }
    final track = queue.current!;
    if (!identical(track, _loaded)) _play(track, url: url);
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
    final value = _player?.value;
    queue.renamed(serial: serial, relPath: relPath, newRelPath: newRelPath);
    final track = queue.current;
    if (!wasCurrent || track == null) return;
    await _play(track);
    final player = _player;
    if (player == null || !identical(track, _loaded)) return;
    try {
      if (value != null && value.position > Duration.zero) {
        await player.seekTo(value.position);
      }
      if (value != null && !value.isPlaying) await player.pause();
    } catch (_) {
      // A player released meanwhile has nowhere to seek.
    }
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
    final player = _player;
    final track = queue.current;
    if (player != null) {
      unawaited(player.value.isPlaying ? player.pause() : player.play());
    } else if (track != null && !_loading) {
      _play(track);
    }
  }

  /// Plays [track], loading it first when nothing is loaded; a track already
  /// playing plays on.
  void play() {
    if (!isPlaying) togglePlay();
  }

  /// Pauses [track] if it is playing.
  void pause() {
    if (isPlaying) unawaited(_player!.pause());
  }

  /// Moves playback to [position] in [track], once it has loaded.
  void seekTo(Duration position) {
    unawaited(_player?.seekTo(position));
  }

  /// Moves playback [skipBackBy] back, no further than the start.
  void skipBack() => _seekBy(-skipBackBy);

  /// Moves playback [skipForwardBy] on, no further than the end.
  void skipForward() => _seekBy(skipForwardBy);

  void _seekBy(Duration delta) {
    final value = _player?.value;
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
    final player = _player;
    if (player == null || player.value.playbackSpeed == speed) return;
    try {
      await player.setPlaybackSpeed(speed);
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
    notifyListeners();
  }

  /// Pauses playback when it reaches [position] in [track], the end of the
  /// chapter playing, in place of any timer set before. Moving on to another
  /// track turns it off.
  void sleepAt(Duration position) {
    _cancelSleep();
    _sleepAt = position;
    notifyListeners();
  }

  /// Turns the sleep timer off.
  void cancelSleep() {
    _cancelSleep();
    notifyListeners();
  }

  void _cancelSleep() {
    _sleepTick?.cancel();
    _sleepTick = null;
    _sleepLeft = null;
    _sleepAt = null;
  }

  /// Mutes the player, or unmutes it back to the leveled volume.
  void toggleMute() {
    _muted = !_muted;
    notifyListeners();
    unawaited(_applyVolume());
  }

  /// Moves on to the queue's next track. At the end of a track repeating
  /// one, plays it again; at the end of the queue, stays.
  void next({bool ended = false}) {
    final track = queue.next(ended: ended);
    if (track == null) return;
    final player = _player;
    if (ended && queue.repeat == MusicRepeatMode.one && player != null) {
      // Wait past video_player's own completion pause().then(seekTo(duration))
      // so seekTo(zero) and the play-history reset happen after the end seek.
      player.pause().then((_) {
        if (_player != player) return;
        player.seekTo(Duration.zero).then((_) {
          if (_player != player) return;
          _playHistory?.reset();
          player.play();
        });
      });
      return;
    }
    _play(track);
  }

  /// Goes back to this track's start, or, near it, to the track before.
  void previous() {
    final player = _player;
    final track = player != null && player.value.position > restartAfter
        ? null
        : queue.previous();
    if (track == null) {
      player?.seekTo(Duration.zero);
    } else {
      _play(track);
    }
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
    _releasePlayer();
    _loaded = null;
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

  void _releasePlayer() {
    _resume?.dispose();
    _resume = null;
    // The player before is let go, not waited on.
    _player?.removeListener(_onPlayerValue);
    _player?.dispose();
    _proxy?.close();
    _player = null;
    _proxy = null;
  }

  /// Plays [track] from [url], or the URL it plays from, in a new player in
  /// place of the one before.
  Future<void> _play(MusicTrack track, {Uri? url}) async {
    final load = ++_loads;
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
    // Moving on from a long file keeps where it got to.
    unawaited(_resume?.flush());
    _releasePlayer();
    _loaded = track;
    _loading = true;
    _error = null;
    _ended = false;
    // A chapter's end is a position in the track before.
    _sleepAt = null;
    _session.update(
      track: track,
      playing: false,
      position: Duration.zero,
      duration: Duration.zero,
    );
    notifyListeners();
    final gainRead = _readGain(track);

    final source = url ?? _mediaUrl(track.relPath, serial: serial);
    VideoPlayerController? player;
    LocalMediaProxy? proxy;
    try {
      // A quark on the local network serves a self-signed cert that the
      // native player refuses. Route through a loopback proxy that terminates
      // TLS in Dart, where the app's trust exception applies.
      if (mediaNeedsLocalProxy(source)) {
        proxy = await LocalMediaProxy.start(source);
      }
      // The music plays on with the app in the background or the screen
      // off; video_player pauses on its own otherwise.
      player = VideoPlayerController.networkUrl(
        proxy?.localUrl ?? source,
        videoPlayerOptions: VideoPlayerOptions(allowBackgroundPlayback: true),
      );
      await player.initialize();
    } catch (e) {
      debugPrint('[music_player_controller.dart] initialize error: $e');
      await player?.dispose();
      // If the server answered 404 or 401, say that. Blaming the codec sends
      // the user off re-encoding a file that was never the problem.
      final upstreamError = proxy?.lastUpstreamError;
      await proxy?.close();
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
      _error = upstreamError?.userMessage ?? Errors.unsupportedAudioFormat;
      notifyListeners();
      return;
    }

    // Waits for the track's leveling, so a loud track does not start loud,
    // and for where a long file stopped, so it does not start at the top.
    final (_, resume) = await (gainRead, _resumeAt(track, player)).wait;
    if (load != _loads) {
      resume?.dispose();
      await player.dispose();
      await proxy?.close();
      return;
    }
    _resume = resume;

    _player = player;
    _proxy = proxy;
    _loading = false;
    notifyListeners();
    player.addListener(_onPlayerValue);
    await _applyVolume();
    if (resume != null) await _applySpeed(_longAudioSpeed.value);

    // A play() the browser blocks for lack of a user gesture does not throw;
    // it leaves the controller in an error state where play does nothing
    // (#2002). Start playback only when the browser will allow it.
    if (_canAutoplay()) {
      try {
        await player.play();
      } catch (_) {
        // A native player that refuses to start leaves the audio paused.
      }
    }
  }

  /// Reads where [track] stopped when it is long enough to remember, and
  /// seeks [player] there; returns what keeps its position from now on, null
  /// for a track too short. A read that fails or takes longer than
  /// [resumeWait] starts it from the top.
  Future<VideoPlaybackController?> _resumeAt(
    MusicTrack track,
    VideoPlayerController player,
  ) async {
    final duration = player.value.duration;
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
        await player.seekTo(at);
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
    final read = _gainOf(track).then<MusicGain?>(
      (gain) => gain,
      onError: (Object e) {
        debugPrint('[music_player_controller.dart] gain read error: $e');
        return null;
      },
    );
    final gain = await read.timeout(
      gainWait,
      onTimeout: () {
        unawaited(read.then((gain) => _gotGain(track, gain)));
        return null;
      },
    );
    _gotGain(track, gain);
  }

  void _gotGain(MusicTrack track, MusicGain? gain) {
    if (!identical(track, _loaded) || _disposed) return;
    if (gain == null && identical(_gainTrack, track)) return;
    _gain = gain;
    _gainTrack = track;
    unawaited(_applyVolume());
  }

  /// Sets the player's volume: none when muted, else [track]'s leveled.
  Future<void> _applyVolume() async {
    final player = _player;
    final track = _loaded;
    if (player == null || track == null || !identical(track, queue.current)) {
      return;
    }
    final volume = _muted
        ? 0.0
        : replayGainVolume(
            mode: _replayGainMode.value,
            gain: identical(_gainTrack, track) ? _gain : null,
            playingAlbum: queue.playingAlbum,
          );
    if (player.value.volume == volume) return;
    try {
      await player.setVolume(volume);
    } catch (_) {
      // A player released meanwhile has no volume to set.
    }
  }

  void _onReplayGainModeChanged() {
    final track = _loaded;
    if (track == null) return;
    unawaited(_readGain(track).then((_) => _applyVolume()));
  }

  void _onPlayerValue() {
    final value = _player?.value;
    final track = _loaded;
    if (value == null || track == null) return;
    _session.update(
      track: track,
      playing: value.isPlaying,
      position: value.position,
      duration: value.duration,
      speed: value.playbackSpeed,
      skips: isLongAudio,
    );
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
    unawaited(
      _resume?.report(
        value.position,
        value.duration,
        isPlaying: value.isPlaying,
      ),
    );
    final sleepAt = _sleepAt;
    // The player says it completed before its position reaches the end.
    if (sleepAt != null && (value.position >= sleepAt || value.isCompleted)) {
      // The end of the chapter: pause here, and at the end of the file stay
      // rather than move on.
      _sleepAt = null;
      _ended = _ended || value.isCompleted;
      pause();
    }
    notifyListeners();
    if (!value.isCompleted) {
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
    _longAudioSpeed.removeListener(_onLongAudioSpeedChanged);
    _cancelSleep();
    final settings = AppSettings.instance;
    settings.activeHostNotifier.removeListener(_onSignInChanged);
    settings.sessionTokenNotifier.removeListener(_onSignInChanged);
    _loads++;
    _releasePlayer();
    _playHistory?.stop();
    unawaited(_nowPlaying?.stop());
    _session.clear();
    super.dispose();
  }
}
