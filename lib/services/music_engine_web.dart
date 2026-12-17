import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:quark/services/music_engine.dart';
import 'package:web/web.dart' as web;

/// The web's [MusicEngine].
MusicEngine createMusicEngine() => WebMusicEngine();

/// The web's [MusicEngine] (#4766): an audio element of its own, apart from
/// every video player, which plays each track loaded into it.
class WebMusicEngine extends ValueNotifier<MusicEngineState>
    implements MusicEngine {
  /// An engine with nothing loaded.
  WebMusicEngine() : super(const MusicEngineState()) {
    _audio.preload = 'auto';
    for (final event in const [
      web.EventStreamProviders.loadedMetadataEvent,
      web.EventStreamProviders.durationChangeEvent,
      web.EventStreamProviders.timeUpdateEvent,
      web.EventStreamProviders.playEvent,
      web.EventStreamProviders.pauseEvent,
      web.EventStreamProviders.seekedEvent,
      web.EventStreamProviders.rateChangeEvent,
      web.EventStreamProviders.endedEvent,
    ]) {
      _events.add(event.forElement(_audio).listen((_) => _sync()));
    }
  }

  final _audio = web.HTMLAudioElement();
  final _events = <StreamSubscription<web.Event>>[];

  /// Counts loads, so one overtaken by a later one gives up.
  int _loads = 0;

  /// Whether a track has loaded, so the element's events mean something.
  bool _loaded = false;

  /// The load waiting on the element; settled early when overtaken.
  Completer<bool>? _pending;

  @override
  Future<void> load(Uri source) async {
    final load = ++_loads;
    _settlePending();
    _loaded = false;
    value = const MusicEngineState();
    final ready = _pending = Completer<bool>();
    final waits = [
      web.EventStreamProviders.loadedMetadataEvent
          .forElement(_audio)
          .listen((_) => _settle(ready, true)),
      web.EventStreamProviders.errorEvent
          .forElement(_audio)
          .listen((_) => _settle(ready, false)),
    ];
    _audio
      ..src = source.toString()
      ..playbackRate = 1
      ..load();
    final ok = await ready.future;
    for (final wait in waits) {
      unawaited(wait.cancel());
    }
    if (load != _loads) return;
    if (!ok) throw const MusicLoadException();
    _loaded = true;
    _sync();
  }

  static void _settle(Completer<bool> completer, bool ok) {
    if (!completer.isCompleted) completer.complete(ok);
  }

  /// Lets a load still waiting on the element go; it has been overtaken.
  void _settlePending() {
    final pending = _pending;
    if (pending != null) _settle(pending, true);
    _pending = null;
  }

  @override
  Future<void> unload() async {
    _loads++;
    _settlePending();
    _loaded = false;
    _audio
      ..pause()
      ..removeAttribute('src')
      ..load();
    value = const MusicEngineState();
  }

  /// Copies the element's state into [value].
  void _sync() {
    if (!_loaded) return;
    value = MusicEngineState(
      position: _duration(_audio.currentTime),
      duration: _duration(_audio.duration),
      playing: !_audio.paused && !_audio.ended,
      completed: _audio.ended,
      speed: _audio.playbackRate.toDouble(),
    );
  }

  /// [seconds] as a duration; zero for the NaN or infinity an element
  /// reports while the length is unknown.
  static Duration _duration(num seconds) => seconds.isFinite && seconds > 0
      ? Duration(
          microseconds: (seconds * Duration.microsecondsPerSecond).round(),
        )
      : Duration.zero;

  @override
  Future<void> play() async => _audio.play().toDart;

  @override
  Future<void> pause() async => _audio.pause();

  @override
  Future<void> seekTo(Duration position) async {
    if (!_loaded) return;
    _audio.currentTime =
        position.inMicroseconds / Duration.microsecondsPerSecond;
  }

  @override
  Future<void> setSpeed(double speed) async => _audio.playbackRate = speed;

  @override
  Future<void> setVolume(double volume) async =>
      _audio.volume = volume.clamp(0.0, 1.0);

  @override
  void dispose() {
    unawaited(unload());
    for (final event in _events) {
      unawaited(event.cancel());
    }
    super.dispose();
  }
}
