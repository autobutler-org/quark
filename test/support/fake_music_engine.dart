import 'package:flutter/foundation.dart';
import 'package:quark/services/music_engine.dart';

/// A [MusicEngine] that loads every track at once and records what it was
/// told. [failLoad] fails each load, as an engine does for a format it
/// cannot decode, and [rejectPlay] refuses play(), as a browser does when
/// autoplay is blocked.
class FakeMusicEngine extends ValueNotifier<MusicEngineState>
    implements MusicEngine {
  FakeMusicEngine({
    this.failLoad = false,
    this.rejectPlay = false,
    this.duration = const Duration(seconds: 10),
  }) : super(const MusicEngineState());

  /// Whether every load fails.
  bool failLoad;

  /// Whether play() throws.
  bool rejectPlay;

  /// The length the next track loaded reports.
  Duration duration;

  /// Every source loaded, in order.
  final List<Uri> loads = [];

  /// How many times play() was called.
  int playCalls = 0;

  /// How many times pause() was called.
  int pauseCalls = 0;

  /// Every position sought to, in order.
  final List<Duration> seeks = [];

  /// Every volume set, in order.
  final List<double> volumes = [];

  /// Every speed set, in order.
  final List<double> speeds = [];

  /// How many times unload() was called.
  int unloads = 0;

  /// Whether dispose() was called.
  bool disposed = false;

  /// Moves the loaded track to [position], as playback would.
  set position(Duration position) => value = _with(position: position);

  /// Reports that the loaded track played to its end, paused there.
  void complete() =>
      value = _with(position: duration, playing: false, completed: true);

  MusicEngineState _with({
    Duration? position,
    bool? playing,
    bool? completed,
    double? speed,
  }) => MusicEngineState(
    position: position ?? value.position,
    duration: value.duration,
    playing: playing ?? value.playing,
    completed: completed ?? value.completed,
    speed: speed ?? value.speed,
  );

  @override
  Future<void> load(Uri source) async {
    loads.add(source);
    value = const MusicEngineState();
    if (failLoad) throw const MusicLoadException();
    value = MusicEngineState(duration: duration);
  }

  @override
  Future<void> unload() async {
    unloads++;
    value = const MusicEngineState();
  }

  @override
  Future<void> play() async {
    playCalls++;
    if (rejectPlay) throw StateError('NotAllowedError');
    value = _with(playing: true, completed: false);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    value = _with(playing: false);
  }

  @override
  Future<void> seekTo(Duration position) async {
    seeks.add(position);
    value = _with(position: position, completed: false);
  }

  @override
  Future<void> setSpeed(double speed) async {
    speeds.add(speed);
    value = _with(speed: speed);
  }

  @override
  Future<void> setVolume(double volume) async => volumes.add(volume);

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}
