import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:quark/services/music_engine.dart';
import 'package:quark/utils/equalizer_audio.dart';
import 'package:quark_widgets/quark_widgets.dart' show EqualizerSettings;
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
///
/// The equalizer (#4766) is a Web Audio graph: each element feeds a preamp,
/// ten peaking filters and a limiter, in that order. An element's sound
/// only goes into the graph once the equalizer is first in use, and then
/// stays there, since an element can never be taken out again; while the
/// equalizer is off the preamp goes straight to the speakers instead. A
/// browser plays silence for a track from another origin that it routes
/// through Web Audio without CORS, so only a track from the page's own
/// origin, which is where a Quark serves its web app from, goes in; the
/// equalizer does not apply to any other.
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

  /// The equalizer [setEqualizer] asked for.
  EqualizerSettings _equalizer = EqualizerSettings.off;

  /// The equalizer's graph, made the first time it is in use.
  ({
    web.AudioContext context,
    web.GainNode preamp,
    List<web.BiquadFilterNode> bands,
    web.DynamicsCompressorNode limiter,
  })?
  _graph;

  /// Whether the graph's preamp feeds its filters, not the speakers.
  bool _filtering = false;

  /// Marks an element whose sound goes through the graph.
  static const _routedAttribute = 'data-quark-equalizer';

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
    if (_isRouted(_audio) && !_routable(source)) {
      // Its sound cannot leave the graph, where this track plays silent.
      final old = _audio;
      _audio = _newElement()
        ..volume = old.volume
        ..muted = old.muted;
      _attach(_audio);
      _empty(old);
    }
    _route(_audio, source);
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
    _route(next, source);
    next
      ..src = source.toString()
      ..load();
  }

  @override
  Future<void> setEqualizer(EqualizerSettings settings) async {
    _equalizer = settings;
    if (_graph == null && !settings.isActive) return;
    final graph = _ensureGraph();
    graph.preamp.gain.value = EqualizerAudio.linear(settings.appliedPreampDb);
    for (final (i, band) in graph.bands.indexed) {
      band.gain.value = settings.gainsDb[i];
    }
    final filtering = settings.isActive;
    if (filtering != _filtering) {
      _filtering = filtering;
      graph.preamp.disconnect();
      graph.preamp.connect(
        filtering ? graph.bands.first : graph.context.destination,
      );
    }
    for (final audio in [_audio, ?_next]) {
      final src = Uri.tryParse(audio.src);
      if (src != null && audio.src.isNotEmpty) _route(audio, src);
    }
    await _resume();
  }

  /// The graph, made now if it was not: preamp, bands and limiter chained,
  /// the preamp going straight to the speakers until [setEqualizer] says
  /// the equalizer is in use.
  ({
    web.AudioContext context,
    web.GainNode preamp,
    List<web.BiquadFilterNode> bands,
    web.DynamicsCompressorNode limiter,
  })
  _ensureGraph() {
    final existing = _graph;
    if (existing != null) return existing;
    final context = web.AudioContext();
    final preamp = context.createGain();
    final bands = [
      for (final hz in EqualizerSettings.bandHz)
        context.createBiquadFilter()
          ..type = 'peaking'
          ..frequency.value = hz.toDouble()
          ..Q.value = EqualizerAudio.octaveQ,
    ];
    // A soft limiter: anything a boost still pushes past -1 dBFS is pressed
    // down hard, with a knee so it starts gently.
    final limiter = context.createDynamicsCompressor()
      ..threshold.value = -1
      ..knee.value = 6
      ..ratio.value = 20
      ..attack.value = 0.003
      ..release.value = 0.25;
    for (var i = 0; i + 1 < bands.length; i++) {
      bands[i].connect(bands[i + 1]);
    }
    bands.last.connect(limiter);
    limiter.connect(context.destination);
    preamp.connect(context.destination);
    _filtering = false;
    return _graph = (
      context: context,
      preamp: preamp,
      bands: bands,
      limiter: limiter,
    );
  }

  /// Whether [audio]'s sound goes through the graph.
  static bool _isRouted(web.HTMLAudioElement audio) =>
      audio.hasAttribute(_routedAttribute);

  /// Whether a track from [source] can go through the graph and still be
  /// heard: one from the page's own origin.
  static bool _routable(Uri source) {
    final page = Uri.base;
    final resolved = page.resolveUri(source);
    return (resolved.scheme == 'http' || resolved.scheme == 'https') &&
        resolved.scheme == page.scheme &&
        resolved.host == page.host &&
        resolved.port == page.port;
  }

  /// Sends [audio]'s sound through the graph while the equalizer is in use
  /// and [source], which it plays, can be heard there.
  void _route(web.HTMLAudioElement audio, Uri source) {
    if (!_equalizer.isActive || _isRouted(audio) || !_routable(source)) {
      return;
    }
    final graph = _ensureGraph();
    graph.context.createMediaElementSource(audio).connect(graph.preamp);
    audio.setAttribute(_routedAttribute, '');
  }

  /// Wakes the graph: a browser starts it suspended until the page has
  /// been interacted with.
  Future<void> _resume() async {
    final context = _graph?.context;
    if (context == null || context.state != 'suspended') return;
    try {
      await context.resume().toDart;
    } catch (e) {
      debugPrint('[music_engine_web.dart] resume refused: $e');
    }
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
  Future<void> play() async {
    await _resume();
    await _audio.play().toDart;
  }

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
    unawaited(_graph?.context.close().toDart);
    for (final event in _events) {
      unawaited(event.cancel());
    }
    unawaited(_advanced.close());
    super.dispose();
  }
}
