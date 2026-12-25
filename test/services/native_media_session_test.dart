import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/media_session_item.dart';
import 'package:quark/services/media_session.dart';
import 'package:quark/services/media_session_io.dart';
import 'package:quark/services/music_audio_handler.dart';

void main() {
  const track = MediaSessionItem(
    id: ':Music/a.mp3',
    title: 'A',
    artist: 'Artist',
    album: 'Album',
    duration: Duration(minutes: 3),
  );
  const covered = MediaSessionItem(
    id: ':Music/b.mp3',
    title: 'B',
    coverPath: 'Music/b.mp3',
  );

  late List<String> calls;
  late List<MusicAudioHandler> registered;
  late DateTime now;
  late Map<String, Completer<Uri?>> covers;
  late NativeMediaSession session;
  late List<PlaybackState> states;

  MediaSessionActions actions() => MediaSessionActions(
    play: () => calls.add('play'),
    pause: () => calls.add('pause'),
    next: () => calls.add('next'),
    previous: () => calls.add('previous'),
    seekTo: (p) => calls.add('seekTo ${p.inSeconds}'),
    seekBackward: () => calls.add('back'),
    seekForward: () => calls.add('forward'),
    seekBackwardBy: const Duration(seconds: 15),
    seekForwardBy: const Duration(seconds: 30),
  );

  void update(
    MediaSessionItem t, {
    bool playing = true,
    Duration position = Duration.zero,
    Duration duration = const Duration(minutes: 3),
    bool skips = false,
  }) => session.update(
    item: t,
    playing: playing,
    position: position,
    duration: duration,
    skips: skips,
  );

  setUp(() {
    calls = [];
    registered = [];
    now = DateTime(2026, 12, 16);
    covers = {};
    session = NativeMediaSession(
      register: (handler) async => registered.add(handler),
      coverOf: (t) => (covers[t.coverPath] = Completer<Uri?>()).future,
      now: () => now,
    );
    session.bind(actions());
    states = [];
    session.handler.playbackState.skip(1).listen(states.add);
  });

  test('starts the system session once, on the first update', () async {
    expect(registered, isEmpty);
    update(track);
    update(track, position: const Duration(minutes: 1));
    await pumpEventQueue();
    expect(registered, [same(session.handler)]);
  });

  test('a system that cannot start leaves the player alone', () async {
    final failing = NativeMediaSession(
      register: (_) async => throw Exception('no session bus'),
      coverOf: (_) async => null,
    );
    failing.update(
      item: track,
      playing: true,
      position: Duration.zero,
      duration: Duration.zero,
    );
    await pumpEventQueue();
    expect(failing.handler.mediaItem.value?.title, 'A');
  });

  test('shows the track, its length from the tags until it loads', () async {
    update(track, playing: false, duration: Duration.zero);
    var item = session.handler.mediaItem.value!;
    expect(item.title, 'A');
    expect(item.artist, 'Artist');
    expect(item.album, 'Album');
    expect(item.duration, const Duration(minutes: 3));
    expect(item.artUri, isNull);

    update(track, playing: false, duration: const Duration(seconds: 181));
    item = session.handler.mediaItem.value!;
    expect(item.duration, const Duration(seconds: 181));
  });

  test('passes on play, pause and seeks, not every tick', () async {
    update(track);
    await pumpEventQueue();
    expect(states, hasLength(1));
    expect(states.last.playing, isTrue);
    expect(states.last.processingState, AudioProcessingState.ready);

    now = now.add(const Duration(seconds: 1));
    update(track, position: const Duration(seconds: 1));
    await pumpEventQueue();
    expect(states, hasLength(1));

    update(track, position: const Duration(minutes: 2));
    await pumpEventQueue();
    expect(states, hasLength(2));
    expect(states.last.updatePosition, const Duration(minutes: 2));

    update(track, playing: false, position: const Duration(minutes: 2));
    await pumpEventQueue();
    expect(states, hasLength(3));
    expect(states.last.playing, isFalse);
    expect(states.last.controls, contains(MediaControl.play));
  });

  test('long audio gets the skip controls', () async {
    update(track);
    expect(
      session.handler.playbackState.value.controls,
      isNot(contains(MediaControl.fastForward)),
    );
    update(track, skips: true);
    final state = session.handler.playbackState.value;
    expect(state.controls, [
      MediaControl.skipToPrevious,
      MediaControl.rewind,
      MediaControl.pause,
      MediaControl.fastForward,
      MediaControl.skipToNext,
    ]);
    expect(state.androidCompactActionIndices, [1, 2, 3]);
    expect(state.systemActions, contains(MediaAction.seek));
  });

  test('adds the cover once found, unless the track moved on', () async {
    update(covered);
    expect(covers.keys, ['Music/b.mp3']);
    covers['Music/b.mp3']!.complete(Uri.file('/cache/b.jpg'));
    await pumpEventQueue();
    expect(session.handler.mediaItem.value!.artUri, Uri.file('/cache/b.jpg'));

    const again = MediaSessionItem(
      id: ':Music/c.mp3',
      title: 'C',
      coverPath: 'Music/c.mp3',
    );
    update(again);
    expect(session.handler.mediaItem.value!.artUri, isNull);
    update(track);
    covers['Music/c.mp3']!.complete(Uri.file('/cache/c.jpg'));
    await pumpEventQueue();
    expect(session.handler.mediaItem.value!.title, 'A');
    expect(session.handler.mediaItem.value!.artUri, isNull);
  });

  test('clear takes the track and the notification down', () async {
    update(track);
    await pumpEventQueue();
    session.clear();
    expect(session.handler.mediaItem.value, isNull);
    expect(
      session.handler.playbackState.value.processingState,
      AudioProcessingState.idle,
    );
    update(track);
    expect(session.handler.mediaItem.value!.title, 'A');
  });

  test('the system controls reach the player', () async {
    final handler = session.handler;
    await handler.play();
    await handler.pause();
    await handler.skipToNext();
    await handler.skipToPrevious();
    await handler.seek(const Duration(seconds: 42));
    await handler.rewind();
    await handler.fastForward();
    await handler.click();
    expect(calls, [
      'play',
      'pause',
      'next',
      'previous',
      'seekTo 42',
      'back',
      'forward',
      'play',
    ]);
  });

  test('stop pauses and takes the notification down', () async {
    update(track);
    await session.handler.stop();
    expect(calls, ['pause']);
    expect(
      session.handler.playbackState.value.processingState,
      AudioProcessingState.idle,
    );
  });

  test('swiping the app away stops paused music, not playing music', () async {
    update(track);
    await session.handler.onTaskRemoved();
    expect(calls, isEmpty);
    update(track, playing: false);
    await session.handler.onTaskRemoved();
    expect(calls, ['pause']);
  });
}
