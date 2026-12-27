import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:quark/services/local_media_proxy.dart';
import 'package:quark/services/music_engine.dart';
import 'package:quark/utils/equalizer_audio.dart';
import 'package:quark_widgets/quark_widgets.dart' show EqualizerSettings;

/// The [MusicEngine] of native builds (#4766): one libmpv player through
/// `media_kit`, which every track is loaded into. Android and iOS bundle an
/// audio-only libmpv, macOS and Windows the one that also plays the app's
/// videos (#5678), and Linux links the system's.
///
/// libmpv keeps playing with the app in the background: on iOS it puts the
/// audio session in the playback category itself, and the app declares the
/// `audio` background mode.
///
/// A Quark on the local network serves a self-signed certificate, and a
/// tailnet Quark is reached through the embedded tunnel, so a track from
/// either plays through a loopback [LocalMediaProxy], which also reports
/// the Quark's own refusal (a 404 or 401) for the user to read.
///
/// The track [setNext] queues goes on libmpv's playlist after the loaded
/// one, so libmpv plays it without a gap (#4804): `gapless-audio` keeps the
/// audio output open across the change whenever the two tracks share a
/// sample format, as an album's do, and `prefetch-playlist` opens the next
/// track before the one playing ends. FFmpeg drops the encoder
/// delay and padding the file declares, such as an MP3's LAME header or an
/// Opus file's pre-skip. The playlist grows by one entry per track played
/// this way, until the next load starts it over.
///
/// The equalizer (#4766) is libmpv's `af` property, one FFmpeg `equalizer`
/// filter per band ([EqualizerAudio.mpvAudioFilter]), and its preamp is
/// folded into libmpv's volume. The audio-only libmpv builds have no
/// limiter, compressor or shelf filter, so nothing catches a peak the
/// filters push past full scale; the preamp keeps the overall gain at or
/// below 0 dB instead.
class MediaKitMusicEngine extends ValueNotifier<MusicEngineState>
    implements MusicEngine {
  /// An engine with nothing loaded. [player] makes the libmpv player the
  /// first time a track loads, and [setProperty] sets one of libmpv's
  /// properties on it; a test passes its own of each.
  MediaKitMusicEngine({
    Player Function()? player,
    Future<void> Function(Player player, String name, String value)?
    setProperty,
  }) : _newPlayer = player ?? _defaultPlayer,
       _setProperty = setProperty ?? _nativeProperty,
       super(const MusicEngineState());

  static Player _defaultPlayer() {
    MediaKit.ensureInitialized();
    return Player(configuration: const PlayerConfiguration(title: 'Quark'));
  }

  static Future<void> _nativeProperty(
    Player player,
    String name,
    String value,
  ) async {
    if (player.platform case final NativePlayer native) {
      await native.setProperty(name, value);
    }
  }

  /// libmpv's volume before anything sets it.
  static const _mpvDefaultVolume = 100.0;

  /// How long a track may take to start loading before it counts as one
  /// that cannot play. libmpv says nothing at all about some failures.
  static const loadTimeout = Duration(seconds: 20);

  final Player Function() _newPlayer;
  final Future<void> Function(Player, String, String) _setProperty;
  Player? _player;
  LocalMediaProxy? _proxy;
  final _streams = <StreamSubscription<Object?>>[];
  final _advanced = StreamController<void>.broadcast(sync: true);

  /// The loudness [setVolume] asked for, from 0 to 1.
  double _volume = 1;

  /// The equalizer [setEqualizer] asked for.
  EqualizerSettings _equalizer = EqualizerSettings.off;

  /// The volume libmpv was last given, so an unchanged one is not sent.
  double _mpvVolume = _mpvDefaultVolume;

  /// Counts loads, so one overtaken by a later one gives up.
  int _loads = 0;

  /// Whether a track has loaded, so the player's state means something.
  bool _loaded = false;

  /// The load waiting on libmpv; settled early when overtaken.
  Completer<bool>? _pending;

  /// Where the loaded track sits in libmpv's playlist. The queued one, if
  /// any, sits right after it.
  int _index = 0;

  /// The track [setNext] queued, and the proxy it plays through.
  ({LocalMediaProxy? proxy})? _next;

  /// Counts [setNext] calls, so one overtaken by a later one gives up.
  int _nextCalls = 0;

  /// Gives up on the queued track while libmpv starts it; null otherwise.
  Timer? _advancing;

  @override
  Stream<void> get advanced => _advanced.stream;

  Player get _ensurePlayer {
    final existing = _player;
    if (existing != null) return existing;
    final player = _player = _newPlayer();
    // weak is libmpv's default; it is set here because gapless playback
    // rests on it: the output only reopens when the format changes.
    unawaited(_property(player, 'gapless-audio', 'weak'));
    unawaited(_property(player, 'prefetch-playlist', 'yes'));
    final filter = EqualizerAudio.mpvAudioFilter(_equalizer);
    if (filter.isNotEmpty) unawaited(_property(player, 'af', filter));
    _mpvVolume = _mpvDefaultVolume;
    unawaited(_applyVolume(player));
    final stream = player.stream;
    _streams.addAll([
      stream.position.listen(_onPosition),
      stream.duration.listen(_sync),
      stream.playing.listen(_sync),
      stream.completed.listen(_sync),
      stream.rate.listen(_sync),
      stream.playlist.listen(_sync),
      stream.error.listen((_) => _failAdvance()),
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

  @override
  Future<void> setNext(Uri? source) async {
    final load = _loads;
    final set = ++_nextCalls;
    final player = _player;
    // While libmpv starts the queued track it is no longer next to replace.
    if (!_loaded || player == null || _advancing != null) return;
    final queued = _next;
    _next = null;
    try {
      if (queued != null) {
        unawaited(queued.proxy?.close());
        // media_kit runs playlist changes in the order they were asked
        // for, so this is the entry queued, even if its add has not run.
        await player.remove(_index + 1);
      }
      if (source == null) return;
      final proxy = mediaNeedsLocalProxy(source)
          ? await LocalMediaProxy.start(source)
          : null;
      if (load != _loads || set != _nextCalls || !_loaded) {
        await proxy?.close();
        return;
      }
      _next = (proxy: proxy);
      await player.add(Media((proxy?.localUrl ?? source).toString()));
    } catch (e) {
      debugPrint('[media_kit_music_engine.dart] setNext error: $e');
    }
  }

  /// A new position is the first sign the queued track is playing, once
  /// libmpv has moved on to it.
  void _onPosition(Duration _) {
    if (_advancing != null) _advance();
    _sync(null);
  }

  /// libmpv has started the queued track: it is the loaded one now.
  void _advance() {
    final next = _next;
    _advancing?.cancel();
    _advancing = null;
    _next = null;
    if (next == null) return;
    _index++;
    unawaited(_proxy?.close());
    _proxy = next.proxy;
    // Speed lasts one track, as it does across a load.
    final player = _player;
    if (player != null && player.state.rate != 1) {
      unawaited(player.setRate(1));
    }
    _advanced.add(null);
  }

  /// The queued track could not start: drop it, and report the track
  /// before as played to its end, so the caller loads the queued one and
  /// hears why it cannot play.
  void _failAdvance() {
    if (_advancing == null) return;
    _advancing!.cancel();
    _advancing = null;
    unawaited(_next?.proxy?.close());
    _next = null;
    final last = value;
    value = MusicEngineState(
      position: last.duration,
      duration: last.duration,
      completed: true,
      speed: last.speed,
    );
  }

  /// Lets go of the loaded track's state and proxy, and of the queued one,
  /// and lets a load still waiting on libmpv go; it has been overtaken.
  void _letGo() {
    final pending = _pending;
    if (pending != null && !pending.isCompleted) pending.complete(true);
    _pending = null;
    _loaded = false;
    unawaited(_proxy?.close());
    _proxy = null;
    _advancing?.cancel();
    _advancing = null;
    unawaited(_next?.proxy?.close());
    _next = null;
    _index = 0;
    value = const MusicEngineState();
  }

  @override
  Future<void> unload() async {
    _loads++;
    _letGo();
    await _player?.stop();
  }

  /// Copies the player's state into [value], except while libmpv starts
  /// the queued track: the track before stays as it ended until the new
  /// one plays or fails.
  void _sync(Object? _) {
    final player = _player;
    if (!_loaded || player == null) return;
    final state = player.state;
    if (_next != null &&
        _advancing == null &&
        state.playlist.index == _index + 1) {
      _advancing = Timer(loadTimeout, _failAdvance);
    }
    if (_advancing != null) return;
    value = MusicEngineState(
      position: state.position,
      duration: state.duration,
      playing: state.playing,
      completed: state.completed,
      speed: state.rate,
    );
  }

  /// media_kit plays a completed playlist from its first entry, which is
  /// an earlier track once tracks have played without a gap; seeking to the
  /// start first plays the loaded track again instead.
  @override
  Future<void> play() async {
    final player = _player;
    if (player == null) return;
    if (player.state.completed) await player.seek(Duration.zero);
    await player.play();
  }

  @override
  Future<void> pause() async => _player?.pause();

  @override
  Future<void> seekTo(Duration position) async => _player?.seek(position);

  @override
  Future<void> setSpeed(double speed) async => _player?.setRate(speed);

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0.0, 1.0).toDouble();
    final player = _player;
    if (player != null) await _applyVolume(player);
  }

  @override
  Future<void> setEqualizer(EqualizerSettings settings) async {
    final filter = EqualizerAudio.mpvAudioFilter(settings);
    final changed = filter != EqualizerAudio.mpvAudioFilter(_equalizer);
    _equalizer = settings;
    final player = _player;
    if (player == null) return;
    if (changed) await _property(player, 'af', filter);
    await _applyVolume(player);
  }

  /// Gives libmpv the loudness asked for with the equalizer's preamp on
  /// top, on libmpv's cubic scale ([EqualizerAudio.mpvVolume]).
  Future<void> _applyVolume(Player player) async {
    final mpv = EqualizerAudio.mpvVolume(
      _volume * EqualizerAudio.linear(_equalizer.appliedPreampDb),
    );
    if (mpv == _mpvVolume) return;
    _mpvVolume = mpv;
    await player.setVolume(mpv);
  }

  /// Sets one of libmpv's properties; one libmpv refuses, such as a filter
  /// this build lacks, is logged and left.
  Future<void> _property(Player player, String name, String value) async {
    try {
      await _setProperty(player, name, value);
    } catch (e) {
      debugPrint('[media_kit_music_engine.dart] $name=$value refused: $e');
    }
  }

  @override
  void dispose() {
    _loads++;
    _letGo();
    for (final stream in _streams) {
      unawaited(stream.cancel());
    }
    unawaited(_advanced.close());
    unawaited(_player?.dispose());
    _player = null;
    super.dispose();
  }
}
