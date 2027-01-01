import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// A [VideoPlayerPlatform] that initializes every player at once and can
/// reject play() the way a browser does when autoplay is blocked.
///
/// video_player_web reports that rejection on the event stream rather than by
/// throwing from play(), so [rejectPlay] does the same. [failInit] fails the
/// load itself, as a browser does for a codec it cannot decode.
class FakeVideoPlayerPlatform extends VideoPlayerPlatform {
  FakeVideoPlayerPlatform({
    this.rejectPlay = false,
    this.playError,
    this.failInit = false,
    this.duration = const Duration(seconds: 10),
    this.size = const Size(640, 360),
  });

  /// Error emitted on the player's event stream when play() runs, overriding
  /// [rejectPlay] when set.
  final PlatformException? playError;

  /// When set, [seekTo] waits for this completer after recording the seek.
  Completer<void>? seekGate;

  /// When set, [pause] waits for this completer before finishing.
  Completer<void>? pauseGate;

  /// The length every player reports once it initializes.
  final Duration duration;

  /// The frame size every player reports once it initializes.
  final Size size;

  /// Whether the video fails to load instead of initializing.
  final bool failInit;

  /// How many times the controller reached the platform's pause().
  int pauseCalls = 0;

  /// Every position the controller sought to, in order.
  final List<Duration> seeks = [];

  /// Every playback speed the controller set, in order.
  final List<double> speeds = [];

  /// Every volume the controller set, in order.
  final List<double> volumes = [];

  /// Current playback position returned by [getPosition].
  Duration position = Duration.zero;

  /// The last looping flag the controller set; null until it sets one.
  bool? looping;

  /// Reports that playback reached the end of the video, on the player
  /// created last.
  void complete() =>
      _events[_lastId]!.add(VideoEvent(eventType: VideoEventType.completed));

  /// Reports that the player created last stopped by itself, as a browser's
  /// does when its video leaves the document.
  void pausedByBrowser() => _events[_lastId]!.add(
    VideoEvent(
      eventType: VideoEventType.isPlayingStateUpdate,
      isPlaying: false,
    ),
  );

  /// Reports that the platform player still considers itself playing, as
  /// ExoPlayer can before an in-flight pause() settles.
  void playingByPlatform() => _events[_lastId]!.add(
    VideoEvent(eventType: VideoEventType.isPlayingStateUpdate, isPlaying: true),
  );

  /// How many players have been created.
  int get created => _lastId;

  /// Whether play() fails with the browser's autoplay error.
  final bool rejectPlay;

  /// How many times the controller reached the platform's play().
  int playCalls = 0;

  /// Whether the last of play() and pause() was play().
  bool playing = false;

  /// Each player's events, by its id. A player of its own each, so a page
  /// that moves on to another file gets a fresh stream.
  final Map<int, StreamController<VideoEvent>> _events = {};
  int _lastId = 0;

  @override
  Future<void> init() async {}

  /// Every player disposed, by its id, in order.
  final List<int> disposed = [];

  @override
  Future<void> dispose(int playerId) async => disposed.add(playerId);

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    _events[++_lastId] = StreamController<VideoEvent>();
    return _lastId;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    final events = _events[playerId]!;
    if (failInit) {
      events.addError(
        PlatformException(
          code: 'MEDIA_ERR_SRC_NOT_SUPPORTED',
          message: 'The video format is not supported',
        ),
      );
    } else {
      events.add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          duration: duration,
          size: size,
        ),
      );
    }
    return events.stream;
  }

  @override
  Future<void> play(int playerId) async {
    playCalls++;
    playing = true;
    if (playError != null) {
      _events[playerId]!.addError(playError!);
    } else if (rejectPlay) {
      _events[playerId]!.addError(
        PlatformException(
          code: 'NotAllowedError',
          message: "play() failed because the user didn't interact first",
        ),
      );
    }
  }

  @override
  Future<void> pause(int playerId) async {
    pauseCalls++;
    final gate = pauseGate;
    if (gate != null) await gate.future;
    playing = false;
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async =>
      this.looping = looping;

  @override
  Future<void> setVolume(int playerId, double volume) async =>
      volumes.add(volume);

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async =>
      speeds.add(speed);

  @override
  Future<void> seekTo(int playerId, Duration position) async {
    seeks.add(position);
    this.position = position;
    final gate = seekGate;
    if (gate != null) await gate.future;
  }

  @override
  Future<Duration> getPosition(int playerId) async => position;

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}

  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(
    int playerId,
    bool preventsDisplaySleepDuringVideoPlayback,
  ) async {}

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}
