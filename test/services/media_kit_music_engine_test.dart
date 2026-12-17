import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:quark/services/media_kit_music_engine.dart';
import 'package:quark/services/music_engine.dart';

/// #4804: the native engine queues the next track on libmpv's playlist and
/// follows libmpv onto it.
void main() {
  final one = Uri.parse('http://quark.test/one.mp3');
  final two = Uri.parse('http://quark.test/two.mp3');
  final three = Uri.parse('http://quark.test/three.mp3');
  late _FakePlayer mpv;
  late MediaKitMusicEngine engine;
  late List<MusicEngineState> states;
  late int advances;

  setUp(() async {
    mpv = _FakePlayer();
    engine = MediaKitMusicEngine(player: () => mpv);
    states = [];
    advances = 0;
    engine.addListener(() => states.add(engine.value));
    engine.advanced.listen((_) {
      advances++;
      // The engine reports the move before it reports the new track.
      expect(engine.value.duration, const Duration(minutes: 3));
    });
    await engine.load(one);
    await engine.play();
  });

  tearDown(() => engine.dispose());

  test('queues the next track after the loaded one', () async {
    await engine.setNext(two);
    expect(mpv.uris, [one.toString(), two.toString()]);

    await engine.setNext(three);
    expect(mpv.uris, [
      one.toString(),
      three.toString(),
    ], reason: 'a new next replaces the one queued');

    await engine.setNext(null);
    expect(mpv.uris, [one.toString()]);
  });

  test('follows libmpv onto the queued track once it plays', () async {
    await engine.setNext(two);
    await mpv.moveOn(const Duration(minutes: 4));
    expect(advances, 0, reason: 'not until it plays');
    expect(engine.value.duration, const Duration(minutes: 3));

    await mpv.tick(const Duration(milliseconds: 100));
    expect(advances, 1);
    expect(engine.value.duration, const Duration(minutes: 4));
    expect(engine.value.position, const Duration(milliseconds: 100));
    expect(states.where((s) => s.completed), isEmpty);

    // The next queued goes after the track playing now.
    await engine.setNext(three);
    expect(mpv.uris.last, three.toString());
    expect(mpv.uris.length, 3);
  });

  test('a queued track that fails ends the loaded one instead', () async {
    await engine.setNext(two);
    await mpv.moveOn(const Duration(minutes: 3));
    mpv.fail();
    await pumpEventQueue();

    expect(advances, 0);
    expect(engine.value.completed, isTrue);
    expect(engine.value.position, const Duration(minutes: 3));
  });

  test('loading drops the queued track', () async {
    await engine.setNext(two);
    await engine.load(three);
    expect(mpv.uris, [three.toString()]);

    await mpv.moveOn(const Duration(minutes: 1));
    await mpv.tick(const Duration(seconds: 1));
    expect(advances, 0);
  });
}

/// A libmpv player that does what the engine asks of it at once, and moves
/// on along its playlist when told to.
class _FakePlayer implements Player {
  var _state = const PlayerState();
  final _playlist = StreamController<Playlist>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _completed = StreamController<bool>.broadcast();
  final _position = StreamController<Duration>.broadcast();
  final _duration = StreamController<Duration>.broadcast();
  final _rate = StreamController<double>.broadcast();
  final _error = StreamController<String>.broadcast();

  List<String> get uris => [for (final m in _state.playlist.medias) m.uri];

  @override
  PlayerState get state => _state;

  @override
  late final PlayerStream stream = PlayerStream(
    _playlist.stream,
    _playing.stream,
    _completed.stream,
    _position.stream,
    _duration.stream,
    const Stream.empty(),
    _rate.stream,
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    _error.stream,
  );

  @override
  PlatformPlayer? get platform => null;

  void _setPlaylist(List<Media> medias, int index) {
    _state = _state.copyWith(playlist: Playlist(medias, index: index));
    _playlist.add(_state.playlist);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    _setPlaylist([playable as Media], 0);
    _state = _state.copyWith(duration: const Duration(minutes: 3));
    _duration.add(_state.duration);
  }

  @override
  Future<void> add(Media media) async =>
      _setPlaylist([..._state.playlist.medias, media], _state.playlist.index);

  @override
  Future<void> remove(int index) async => _setPlaylist(
    [..._state.playlist.medias]..removeAt(index),
    _state.playlist.index,
  );

  /// Starts the next entry, [length] long, without playing any of it yet.
  Future<void> moveOn(Duration length) async {
    _setPlaylist(_state.playlist.medias, _state.playlist.index + 1);
    _state = _state.copyWith(duration: length);
    _duration.add(length);
    await pumpEventQueue();
  }

  /// Plays the entry started to [position].
  Future<void> tick(Duration position) async {
    _state = _state.copyWith(position: position);
    _position.add(position);
    await pumpEventQueue();
  }

  /// Reports that the entry started cannot play.
  void fail() => _error.add('Failed to open');

  @override
  Future<void> play() async {
    _state = _state.copyWith(playing: true);
    _playing.add(true);
  }

  @override
  Future<void> setRate(double rate) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
