import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:quark/services/local_media_proxy.dart';
import 'package:quark/services/music_engine.dart';

/// The [MusicEngine] of native builds (#4766): one libmpv player through
/// `media_kit`, which every track is loaded into. `media_kit_libs_audio`
/// supplies libmpv on Android and iOS; Linux links the system's.
///
/// libmpv keeps playing with the app in the background: on iOS it puts the
/// audio session in the playback category itself, and the app declares the
/// `audio` background mode.
///
/// A Quark on the local network serves a self-signed certificate, and a
/// tailnet Quark is reached through the embedded tunnel, so a track from
/// either plays through a loopback [LocalMediaProxy], which also reports
/// the Quark's own refusal (a 404 or 401) for the user to read.
class MediaKitMusicEngine extends ValueNotifier<MusicEngineState>
    implements MusicEngine {
  /// An engine with nothing loaded. [player] makes the libmpv player the
  /// first time a track loads; a test passes its own.
  MediaKitMusicEngine({Player Function()? player})
    : _newPlayer = player ?? _defaultPlayer,
      super(const MusicEngineState());

  static Player _defaultPlayer() {
    MediaKit.ensureInitialized();
    return Player(configuration: const PlayerConfiguration(title: 'Quark'));
  }

  /// How long a track may take to start loading before it counts as one
  /// that cannot play. libmpv says nothing at all about some failures.
  static const loadTimeout = Duration(seconds: 20);

  final Player Function() _newPlayer;
  Player? _player;
  LocalMediaProxy? _proxy;
  final _streams = <StreamSubscription<Object?>>[];
  double? _volume;

  /// Counts loads, so one overtaken by a later one gives up.
  int _loads = 0;

  /// Whether a track has loaded, so the player's state means something.
  bool _loaded = false;

  /// The load waiting on libmpv; settled early when overtaken.
  Completer<bool>? _pending;

  Player get _ensurePlayer {
    final existing = _player;
    if (existing != null) return existing;
    final player = _player = _newPlayer();
    final stream = player.stream;
    _streams.addAll([
      stream.position.listen(_sync),
      stream.duration.listen(_sync),
      stream.playing.listen(_sync),
      stream.completed.listen(_sync),
      stream.rate.listen(_sync),
    ]);
    return player;
  }

  @override
  Future<void> load(Uri source) async {
    final load = ++_loads;
    _letGo();
    final player = _ensurePlayer;
    LocalMediaProxy? proxy;
    var ok = false;
    try {
      if (mediaNeedsLocalProxy(source)) {
        proxy = await LocalMediaProxy.start(source);
      }
      if (load == _loads) {
        ok = await _open(player, proxy?.localUrl ?? source);
      }
    } catch (e) {
      debugPrint('[media_kit_music_engine.dart] load error: $e');
    }
    if (load != _loads) {
      await proxy?.close();
      return;
    }
    if (!ok) {
      // If the server answered 404 or 401, say that. Blaming the codec sends
      // the user off re-encoding a file that was never the problem.
      final upstreamError = proxy?.lastUpstreamError;
      await proxy?.close();
      unawaited(player.stop());
      throw MusicLoadException(upstreamError?.userMessage);
    }
    _proxy = proxy;
    _loaded = true;
    if (player.state.rate != 1) await player.setRate(1);
    _sync(null);
  }

  /// Opens [url] paused and waits until libmpv knows its length, which is
  /// when it can play; false if libmpv reports an error first or nothing
  /// within [loadTimeout].
  Future<bool> _open(Player player, Uri url) async {
    final ready = _pending = Completer<bool>();
    void settle(bool ok) {
      if (!ready.isCompleted) ready.complete(ok);
    }

    final waits = [
      player.stream.duration.listen((d) {
        if (d > Duration.zero) settle(true);
      }),
      player.stream.error.listen((e) {
        debugPrint('[media_kit_music_engine.dart] libmpv error: $e');
        settle(false);
      }),
    ];
    try {
      // Opening resets the length to zero first, so only the new track's
      // length settles the wait.
      await player.open(Media(url.toString()), play: false);
      if (player.state.duration > Duration.zero) settle(true);
      return await ready.future.timeout(loadTimeout, onTimeout: () => false);
    } finally {
      for (final wait in waits) {
        unawaited(wait.cancel());
      }
    }
  }

  /// Lets go of the loaded track's state and proxy, and lets a load still
  /// waiting on libmpv go; it has been overtaken.
  void _letGo() {
    final pending = _pending;
    if (pending != null && !pending.isCompleted) pending.complete(true);
    _pending = null;
    _loaded = false;
    unawaited(_proxy?.close());
    _proxy = null;
    value = const MusicEngineState();
  }

  @override
  Future<void> unload() async {
    _loads++;
    _letGo();
    await _player?.stop();
  }

  /// Copies the player's state into [value].
  void _sync(Object? _) {
    final player = _player;
    if (!_loaded || player == null) return;
    final state = player.state;
    value = MusicEngineState(
      position: state.position,
      duration: state.duration,
      playing: state.playing,
      completed: state.completed,
      speed: state.rate,
    );
  }

  @override
  Future<void> play() async => _player?.play();

  @override
  Future<void> pause() async => _player?.pause();

  @override
  Future<void> seekTo(Duration position) async => _player?.seek(position);

  @override
  Future<void> setSpeed(double speed) async => _player?.setRate(speed);

  /// libmpv's volume runs from 0 to 100.
  @override
  Future<void> setVolume(double volume) async {
    final player = _player;
    final clamped = volume.clamp(0.0, 1.0).toDouble();
    if (player == null || _volume == clamped) return;
    _volume = clamped;
    await player.setVolume(clamped * 100);
  }

  @override
  void dispose() {
    _loads++;
    _letGo();
    for (final stream in _streams) {
      unawaited(stream.cancel());
    }
    unawaited(_player?.dispose());
    _player = null;
    super.dispose();
  }
}
