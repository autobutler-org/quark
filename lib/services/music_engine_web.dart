import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:quark/services/music_engine.dart';
import 'package:web/web.dart' as web;

/// The web's [MusicEngine].
MusicEngine createMusicEngine() => WebMusicEngine();

/// The web's [MusicEngine] (#4766): an audio element of its own, apart from
/// every video player, which plays each track loaded into it.
///
/// It is not gapless, and an audio element cannot be (#4804): the element
/// gives no way to start one file on the sample another ends, nor to trim
/// the encoder's delay and padding, so those play as silence. The track
/// [setNext] queues gets a second element that buffers it while this one
/// plays; when this one ends, that element starts at once and takes over.
/// That saves loading the track after the end, but the `ended` event and
/// the start still leave a gap, short and uneven, between tracks.
class WebMusicEngine extends ValueNotifier<MusicEngineState>
    implements MusicEngine {
  /// An engine with nothing loaded.
  WebMusicEngine() : super(const MusicEngineState()) {
    _attach(_audio);
  }

  var _audio = _newElement();
  final _events = <StreamSubscription<web.Event>>[];
  final _advanced = StreamController<void>.broadcast(sync: true);

  /// The element buffering the queued track, and whether it failed to.
  web.HTMLAudioElement? _next;
  bool _nextFailed = false;
  StreamSubscription<web.Event>? _nextError;

  /// Counts loads, so one overtaken by a later one gives up.
  int _loads = 0;

  /// Whether a track has loaded, so the element's events mean something.
  bool _loaded = false;

  /// The load waiting on the element; settled early when overtaken.
  Completer<bool>? _pending;

  @override
  Stream<void> get advanced => _advanced.stream;

  static web.HTMLAudioElement _newElement() =>
      web.HTMLAudioElement()..preload = 'auto';

  /// Follows [audio]'s media events, in place of the element before.
  void _attach(web.HTMLAudioElement audio) {
    for (final event in _events) {
      unawaited(event.cancel());
    }
    _events.clear();
    for (final event in const [
      web.EventStreamProviders.loadedMetadataEvent,
      web.EventStreamProviders.durationChangeEvent,
      web.EventStreamProviders.timeUpdateEvent,
      web.EventStreamProviders.playEvent,
      web.EventStreamProviders.pauseEvent,
      web.EventStreamProviders.seekedEvent,
      web.EventStreamProviders.rateChangeEvent,
    ]) {
      _events.add(event.forElement(audio).listen((_) => _sync()));
    }
    _events.add(
      web.EventStreamProviders.endedEvent
          .forElement(audio)
          .listen((_) => unawaited(_onEnded())),
    );
  }

  @override
  Future<void> load(Uri source) async {
    final load = ++_loads;
    _settlePending();
    _dropNext();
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
  Future<void> setNext(Uri? source) async {
    _dropNext();
    if (source == null || !_loaded) return;
    final next = _next = _newElement();
    _nextFailed = false;
    _nextError = web.EventStreamProviders.errorEvent
        .forElement(next)
        .listen((_) => _nextFailed = true);
    next
      ..src = source.toString()
      ..load();
  }

  /// Lets go of the element buffering the queued track.
  void _dropNext() {
    unawaited(_nextError?.cancel());
    _nextError = null;
    final next = _next;
    _next = null;
    if (next != null) _empty(next);
  }

  static void _empty(web.HTMLAudioElement audio) => audio
    ..pause()
    ..removeAttribute('src')
    ..load();

  /// At the end of the track, starts the queued one in its own element and
  /// makes it the loaded one. With nothing queued, or a queued track that
  /// failed to buffer or that the browser will not start, the track simply
  /// ends.
  Future<void> _onEnded() async {
    final next = _next;
    if (next == null || _nextFailed || !_loaded) {
      _dropNext();
      return _sync();
    }
    final load = _loads;
    final ended = _audio;
    next
      ..volume = ended.volume
      ..muted = ended.muted;
    try {
      await next.play().toDart;
    } catch (_) {
      if (load == _loads && identical(next, _next)) {
        _dropNext();
        _sync();
      }
      return;
    }
    if (load != _loads || !identical(next, _next)) return;
    unawaited(_nextError?.cancel());
    _nextError = null;
    _next = null;
    _audio = next;
    _attach(next);
    _empty(ended);
    _advanced.add(null);
    _sync();
  }

  @override
  Future<void> unload() async {
    _loads++;
    _settlePending();
    _dropNext();
    _loaded = false;
    _empty(_audio);
    value = const MusicEngineState();
  }

  /// Copies the element's state into [value]. At the end of a track with
  /// one queued it waits: the element pauses before it says it ended, and
  /// [_onEnded] decides whether the track moves on or just ends.
  void _sync() {
    if (!_loaded || (_audio.ended && _next != null && !_nextFailed)) return;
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
    unawaited(_advanced.close());
    super.dispose();
  }
}
