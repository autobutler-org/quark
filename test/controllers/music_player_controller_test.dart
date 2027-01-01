// cspell:ignore unmuting unleveled

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/controllers/video_playback_controller.dart';
import 'package:quark/models/audiobook_manifest.dart';
import 'package:quark/models/music_gain.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/demo_library.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/kiosk_speaker.dart';
import 'package:quark/services/music_engine.dart';
import 'package:quark/services/now_playing_reporter.dart';
import 'package:quark/services/play_history_reporter.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';
import '../support/fake_media_session.dart';
import '../support/fake_music_engine.dart';

/// #4764: the app's one player outlives the page that started it, and
/// belongs to one sign-in.
void main() {
  const one = MusicTrack(relPath: 'Music/one.mp3', title: 'One');
  const two = MusicTrack(relPath: 'Music/two.mp3', title: 'Two');
  late FakeMusicEngine engine;
  late String owner;
  late PlayQueueController queue;
  late MusicPlayerController player;
  late int cleared;
  late bool canAutoplay;
  late FakeMediaSession session;

  Uri media(String relPath, {String? serial}) => Uri.http(
    'quark.test',
    '$apiBasePath/files/download',
    {'filePath': relPath, 'serial': ?serial},
  );

  MusicPlayerController makePlayer({
    Future<MusicGain?> Function(MusicTrack track)? gainOf,
    ValueListenable<ReplayGainMode>? replayGainMode,
    LoadPlayback? loadPosition,
    SavePlayback? savePosition,
    ValueNotifier<double>? longAudioSpeed,
    ValueListenable<EqualizerSettings>? equalizer,
    FakeMusicEngine? withEngine,
    KioskSpeaker? speaker,
    Stream<FileEvent>? events,
    ValueNotifier<double>? volume,
  }) => MusicPlayerController(
    queue: queue,
    volume: volume ??= ValueNotifier(1.0),
    setVolumeLevel: (level) async => volume!.value = level,
    speaker: speaker,
    events: events,
    longAudioSpeed: longAudioSpeed ?? ValueNotifier(1.0),
    setLongAudioSpeed: (speed) async => longAudioSpeed?.value = speed,
    gainOf: gainOf,
    loadPosition:
        loadPosition ?? (relPath, {serial}) async => const PlaybackPosition(),
    savePosition:
        savePosition ??
        (relPath, {serial, required position, required duration}) async =>
            const PlaybackPosition(),
    replayGainMode: replayGainMode,
    equalizer: equalizer ?? ValueNotifier(EqualizerSettings.off),
    canAutoplay: () => canAutoplay,
    mediaUrl: media,
    mediaSession: session,
    engine: () => withEngine ?? engine,
    playHistoryReporter: (serial, relPath) => PlayHistoryReporter(
      serial: serial,
      relPath: relPath,
      record: ({required serial, required relPath}) async {},
    ),
    nowPlayingReporter: (serial, relPath) => NowPlayingReporter(
      serial: serial,
      relPath: relPath,
      report:
          ({
            required serial,
            required relPath,
            required positionMs,
            required durationMs,
            required paused,
          }) async {},
      clear: () async => cleared++,
    ),
  );

  setUp(() {
    engine = FakeMusicEngine();
    owner = 'quark.test\nann-token';
    cleared = 0;
    canAutoplay = false;
    session = FakeMediaSession();
    queue = PlayQueueController(owner: () => owner);
    player = makePlayer();
  });

  tearDown(() => player.dispose());

  /// Lets the player load: its futures run on the test's clock.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('a queue it did not load plays when play is pressed', (
    tester,
  ) async {
    // As after a restart: the queue is back, nothing is loaded. A press is
    // what lets a browser play.
    canAutoplay = true;
    queue.playFrom([one, two], one);
    expect(player.track, one);
    expect(player.player, isNull);

    player.togglePlay();
    await settle(tester);

    expect(engine.loads.length, 1);
    expect(engine.playCalls, 1);
    expect(player.player, isNotNull);

    await player.stop();
    await tester.pump();
  });

  testWidgets('a track that ends moves on to the next', (tester) async {
    queue.playFrom([one, two], one);
    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);

    engine.complete();
    await settle(tester);

    expect(player.track, two);
    expect(engine.loads.length, 2);

    await player.stop();
    await tester.pump();
  });

  testWidgets('opening the file already playing plays on', (tester) async {
    queue.playFrom([one, two], one);
    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);

    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);

    expect(engine.loads.length, 1);

    await player.stop();
    await tester.pump();
  });

  testWidgets(
    'opening a demo asset URL keeps the queued songs and tags for skip controls (#6006)',
    (tester) async {
      canAutoplay = true;
      final first = DemoLibrary.songs[0];
      final second = DemoLibrary.songs[1];
      final firstTrack = MusicTrack(
        relPath: first.file.path,
        title: first.title,
        artist: first.artist,
        album: first.album,
      );
      final secondTrack = MusicTrack(
        relPath: second.file.path,
        title: second.title,
        artist: second.artist,
        album: second.album,
      );
      player.dispose();
      player = MusicPlayerController(
        queue: queue,
        longAudioSpeed: ValueNotifier(1.0),
        setLongAudioSpeed: (_) async {},
        loadPosition: (relPath, {serial}) async => const PlaybackPosition(),
        savePosition:
            (relPath, {serial, required position, required duration}) async =>
                const PlaybackPosition(),
        equalizer: ValueNotifier(EqualizerSettings.off),
        canAutoplay: () => canAutoplay,
        mediaUrl: (relPath, {serial}) => DemoLibrary.mediaUrl(relPath),
        mediaSession: session,
        engine: () => engine,
        playHistoryReporter: (serial, relPath) => PlayHistoryReporter(
          serial: serial,
          relPath: relPath,
          record: ({required serial, required relPath}) async {},
        ),
        nowPlayingReporter: (serial, relPath) => NowPlayingReporter(
          serial: serial,
          relPath: relPath,
          report:
              ({
                required serial,
                required relPath,
                required positionMs,
                required durationMs,
                required paused,
              }) async {},
          clear: () async => cleared++,
        ),
      );
      await player.start();

      queue.playFrom([firstTrack, secondTrack], firstTrack);
      player.open(DemoLibrary.mediaUrl(firstTrack.relPath), 'First Light.mp3');
      await settle(tester);

      expect(player.track, same(firstTrack));
      expect(player.track?.title, 'First Light');
      expect(player.track?.artist, 'The Demo Trio');
      expect(queue.upcoming(), [secondTrack]);

      session.actions!.next();
      await settle(tester);
      expect(player.track, same(secondTrack));

      session.actions!.previous();
      await settle(tester);
      expect(player.track, same(firstTrack));

      await player.stop();
      await tester.pump();
    },
  );

  testWidgets('a renamed file plays on from its new name (#4930)', (
    tester,
  ) async {
    canAutoplay = true;
    queue.playFrom([one, two], one);
    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);
    await player.player!.seekTo(const Duration(seconds: 3));
    await player.player!.pause();
    final pauses = engine.pauseCalls;

    await player.renamed(
      serial: '',
      relPath: one.relPath,
      newRelPath: 'Music/first.mp3',
    );
    await settle(tester);

    expect(player.track?.relPath, 'Music/first.mp3');
    // A tagged title stays; only the file moved.
    expect(player.track?.title, 'One');
    expect(engine.loads.length, 2);
    expect(engine.loads.last.toString(), contains('first.mp3'));
    expect(engine.seeks.last, const Duration(seconds: 3));
    // It was paused, so it stays paused.
    expect(engine.pauseCalls, greaterThan(pauses));

    await player.stop();
    await tester.pump();
  });

  testWidgets('renaming a file not playing only moves it in the queue', (
    tester,
  ) async {
    queue.playFrom([one, two], one);
    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);

    await player.renamed(
      serial: '',
      relPath: two.relPath,
      newRelPath: 'Music/second.mp3',
    );
    await settle(tester);

    expect(engine.loads.length, 1);
    expect(queue.upcoming().single.relPath, 'Music/second.mp3');

    await player.stop();
    await tester.pump();
  });

  testWidgets('a change of sign-in stops it and drops the queue', (
    tester,
  ) async {
    await player.start();
    final settings = AppSettings.instance;
    final token = settings.sessionTokenNotifier.value;
    addTearDown(() => settings.sessionTokenNotifier.value = token);
    queue.playFrom([one, two], one);
    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);
    player.togglePlay();
    await settle(tester);
    expect(player.isPlaying, isTrue);

    owner = 'quark.test\nnull';
    settings.sessionTokenNotifier.value = 'signed-out-${token ?? ''}';
    await settle(tester);

    expect(player.player, isNull);
    expect(player.track, isNull);
    expect(cleared, 1, reason: 'the photo frame stops showing it');
  });

  testWidgets('close stops it and empties the queue', (tester) async {
    queue.playFrom([one, two], one);
    queue.addToQueue(two);
    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);
    player.togglePlay();
    await settle(tester);

    await player.close();
    await tester.pump();

    expect(player.player, isNull);
    expect(player.track, isNull);
    expect(queue.queued, isEmpty);
    expect(cleared, 1);
  });

  testWidgets('the system session shows the track and clears on stop', (
    tester,
  ) async {
    canAutoplay = true;
    queue.playFrom([one, two], one);
    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);

    expect(session.item?.id, ':${one.relPath}');
    expect(session.playing, isTrue);

    await player.stop();
    await tester.pump();

    expect(session.item, isNull);
    expect(session.cleared, isTrue);
  });

  testWidgets('media keys play, pause, skip and seek it (#4768)', (
    tester,
  ) async {
    canAutoplay = true;
    await player.start();
    final actions = session.actions!;
    queue.playFrom([one, two], one);

    actions.play();
    await settle(tester);
    expect(engine.playCalls, 1);
    expect(player.isPlaying, isTrue);

    final pauses = engine.pauseCalls;
    actions.pause();
    await settle(tester);
    expect(engine.pauseCalls, pauses + 1);
    expect(player.isPlaying, isFalse);

    actions.seekTo(const Duration(seconds: 5));
    await settle(tester);
    expect(engine.seeks.last, const Duration(seconds: 5));

    // The next track starts at its beginning, where previous goes back a
    // track rather than to the start of this one.
    engine.position = Duration.zero;
    actions.next();
    await settle(tester);
    expect(player.track, two);
    expect(session.item?.id, ':${two.relPath}');

    actions.previous();
    await settle(tester);
    expect(player.track, one);

    await player.stop();
    await tester.pump();
  });

  testWidgets('going to the background does not pause it (#4768)', (
    tester,
  ) async {
    canAutoplay = true;
    queue.playFrom([one, two], one);
    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);
    expect(player.isPlaying, isTrue);
    final pauses = engine.pauseCalls;

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await settle(tester);

    expect(engine.pauseCalls, pauses);
    expect(player.isPlaying, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    await player.stop();
    await tester.pump();
  });

  group('resume position (#2984)', () {
    const book = MusicTrack(relPath: 'Books/book.mp3', title: 'Book');
    const shortBook = MusicTrack(relPath: 'Books/short.m4b', title: 'Short');
    late List<String> loads;
    late List<(String, Duration, Duration)> saves;
    late PlaybackPosition stored;

    void useLength(Duration duration) {
      engine.duration = duration;
    }

    setUp(() {
      player.dispose();
      loads = [];
      saves = [];
      stored = const PlaybackPosition(position: Duration(minutes: 25));
      player = makePlayer(
        loadPosition: (relPath, {serial}) async {
          loads.add(relPath);
          return stored;
        },
        savePosition:
            (relPath, {serial, required position, required duration}) async {
              saves.add((relPath, position, duration));
              return PlaybackPosition(position: position, duration: duration);
            },
      );
    });

    testWidgets('a long file starts where it stopped and saves on pause', (
      tester,
    ) async {
      useLength(const Duration(hours: 1));
      queue.playFrom([book], book);
      player.open(media(book.relPath), 'book.mp3');
      await settle(tester);

      expect(loads, ['Books/book.mp3']);
      expect(engine.seeks, [const Duration(minutes: 25)]);

      player.togglePlay();
      await settle(tester);
      player.togglePlay();
      await settle(tester);

      expect(saves, [
        (
          'Books/book.mp3',
          const Duration(minutes: 25),
          const Duration(hours: 1),
        ),
      ]);

      await player.stop();
      await tester.pump();
    });

    testWidgets('moving on and closing save the long file', (tester) async {
      useLength(const Duration(hours: 1));
      queue.playFrom([book, one], book);
      player.open(media(book.relPath), 'book.mp3');
      await settle(tester);
      player.togglePlay();
      await settle(tester);

      player.next();
      await settle(tester);
      expect(saves.single.$1, 'Books/book.mp3');

      saves.clear();
      queue.playFrom([book], book);
      player.open(media(book.relPath), 'book.mp3');
      await settle(tester);
      player.togglePlay();
      await settle(tester);
      engine.position = const Duration(minutes: 30);
      await tester.pump(const Duration(seconds: 1));
      await player.close();
      await tester.pump();

      expect(saves.single.$1, 'Books/book.mp3');
      expect(saves.single.$2, const Duration(minutes: 30));
    });

    testWidgets('music under twenty minutes neither resumes nor saves', (
      tester,
    ) async {
      useLength(const Duration(minutes: 5));
      queue.playFrom([one], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);
      player.togglePlay();
      await settle(tester);
      player.togglePlay();
      await settle(tester);

      expect(loads, isEmpty);
      expect(saves, isEmpty);
      expect(engine.seeks, isEmpty);

      await player.stop();
      await tester.pump();
    });

    testWidgets('an m4b resumes whatever its length', (tester) async {
      useLength(const Duration(minutes: 5));
      stored = const PlaybackPosition(position: Duration(minutes: 2));
      queue.playFrom([shortBook], shortBook);
      player.open(media(shortBook.relPath), 'short.m4b');
      await settle(tester);

      expect(loads, ['Books/short.m4b']);
      expect(engine.seeks, [const Duration(minutes: 2)]);

      await player.stop();
      await tester.pump();
    });

    testWidgets('a finished file starts from the top', (tester) async {
      useLength(const Duration(hours: 1));
      stored = const PlaybackPosition(watched: true);
      queue.playFrom([book], book);
      player.open(media(book.relPath), 'book.mp3');
      await settle(tester);

      expect(loads, ['Books/book.mp3']);
      expect(engine.seeks, isEmpty);

      await player.stop();
      await tester.pump();
    });

    testWidgets('a change of sign-in saves nothing as the next account', (
      tester,
    ) async {
      useLength(const Duration(hours: 1));
      await player.start();
      final settings = AppSettings.instance;
      final token = settings.sessionTokenNotifier.value;
      addTearDown(() => settings.sessionTokenNotifier.value = token);
      queue.playFrom([book], book);
      player.open(media(book.relPath), 'book.mp3');
      await settle(tester);
      player.togglePlay();
      await settle(tester);
      engine.position = const Duration(minutes: 40);
      await tester.pump(const Duration(seconds: 1));

      owner = 'quark.test\nnull';
      settings.sessionTokenNotifier.value = 'signed-out-${token ?? ''}';
      await settle(tester);

      expect(player.player, isNull);
      expect(saves, isEmpty);
    });
  });

  group('audiobook controls (#4931)', () {
    const book = MusicTrack(relPath: 'Books/book.mp3', title: 'Book');
    late ValueNotifier<double> speed;

    setUp(() {
      player.dispose();
      engine.duration = const Duration(hours: 1);
      speed = ValueNotifier(1.5);
      player = makePlayer(longAudioSpeed: speed);
    });

    Future<void> openBook(
      WidgetTester tester, {
      List<MusicTrack>? queued,
    }) async {
      queue.playFrom(queued ?? [book], book);
      player.open(media(book.relPath), 'book.mp3');
      await settle(tester);
    }

    testWidgets('long audio plays at the device speed, music at its own', (
      tester,
    ) async {
      await openBook(tester, queued: [book, one]);
      expect(player.isLongAudio, isTrue);
      expect(player.speed, 1.5);
      expect(player.speeds.last, 3.0);

      player.setSpeed(2.5);
      await settle(tester);
      expect(speed.value, 2.5);
      expect(player.speed, 2.5);

      engine.duration = const Duration(seconds: 10);
      player.next();
      await settle(tester);
      expect(player.isLongAudio, isFalse);
      expect(player.speed, 1.0);

      player.setSpeed(0.75);
      await settle(tester);
      expect(player.speed, 0.75);
      expect(speed.value, 2.5, reason: 'music keeps no speed');

      await player.stop();
      await tester.pump();
    });

    testWidgets('skips stay inside the file, from the page or the system', (
      tester,
    ) async {
      await player.start();
      await openBook(tester);
      expect(session.skips, isTrue);

      engine.position = const Duration(seconds: 10);
      player.skipBack();
      await settle(tester);
      expect(engine.seeks.last, Duration.zero);

      session.actions!.seekForward();
      await settle(tester);
      expect(engine.seeks.last, const Duration(seconds: 30));

      player.seekTo(const Duration(minutes: 59, seconds: 50));
      await settle(tester);
      session.actions!.seekForward();
      await settle(tester);
      expect(engine.seeks.last, const Duration(hours: 1));

      session.actions!.seekBackward();
      await settle(tester);
      expect(engine.seeks.last, const Duration(minutes: 59, seconds: 45));

      await player.stop();
      await tester.pump();
    });

    testWidgets('music offers the system no skips', (tester) async {
      engine.duration = const Duration(seconds: 10);
      queue.playFrom([one], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);
      player.seekTo(const Duration(seconds: 1));
      await settle(tester);

      expect(player.isLongAudio, isFalse);
      expect(session.skips, isFalse);

      await player.stop();
      await tester.pump();
    });

    testWidgets('the sleep timer pauses after that long playing', (
      tester,
    ) async {
      canAutoplay = true;
      await openBook(tester);
      expect(player.isPlaying, isTrue);

      player.sleepAfter(const Duration(seconds: 3));
      expect(player.sleepRemaining, const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 1));
      expect(player.sleepRemaining, const Duration(seconds: 2));

      // Paused time does not count.
      player.pause();
      await tester.pump(const Duration(seconds: 5));
      expect(player.sleepRemaining, const Duration(seconds: 2));

      player.play();
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(player.isPlaying, isFalse);
      expect(player.sleepTimerOn, isFalse);
      expect(player.sleepRemaining, isNull);

      await player.stop();
      await tester.pump();
    });

    testWidgets('turning the timer off keeps playing', (tester) async {
      canAutoplay = true;
      await openBook(tester);
      player.sleepAfter(const Duration(seconds: 2));
      player.cancelSleep();
      await tester.pump(const Duration(seconds: 3));

      expect(player.isPlaying, isTrue);
      expect(player.sleepTimerOn, isFalse);

      await player.stop();
      await tester.pump();
    });

    testWidgets('the chapter-end timer pauses there', (tester) async {
      canAutoplay = true;
      await openBook(tester);
      player.sleepAt(const Duration(minutes: 5));
      engine.position = const Duration(minutes: 4);
      await tester.pump(const Duration(seconds: 1));
      expect(player.sleepRemaining, const Duration(minutes: 1) * (1 / 1.5));

      engine.position = const Duration(minutes: 5);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);

      expect(player.isPlaying, isFalse);
      expect(player.sleepTimerOn, isFalse);

      await player.stop();
      await tester.pump();
    });

    testWidgets('at the end of the last chapter it stays on the file', (
      tester,
    ) async {
      canAutoplay = true;
      await openBook(tester, queued: [book, one]);
      player.sleepAt(const Duration(hours: 1));

      engine.complete();
      await settle(tester);

      expect(player.track, book);
      expect(player.isPlaying, isFalse);

      await player.stop();
      await tester.pump();
    });

    testWidgets('moving on drops a chapter-end timer, not a countdown', (
      tester,
    ) async {
      await openBook(tester, queued: [book, two]);
      player.sleepAt(const Duration(minutes: 5));
      player.next();
      await settle(tester);
      expect(player.sleepTimerOn, isFalse);

      player.sleepAfter(const Duration(minutes: 15));
      player.previous();
      await settle(tester);
      expect(player.sleepTimerOn, isTrue);

      await player.stop();
      await tester.pump();
      expect(player.sleepTimerOn, isFalse);
    });
  });

  group('gapless (#4804)', () {
    const three = MusicTrack(relPath: 'Music/three.mp3', title: 'Three');

    testWidgets('the engine is given the next track and moves on by itself', (
      tester,
    ) async {
      canAutoplay = true;
      queue.playFrom([one, two, three], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);
      expect(engine.next, media(two.relPath));

      engine.advance();
      await settle(tester);

      expect(player.track, two);
      expect(player.player, same(engine));
      expect(player.isPlaying, isTrue);
      expect(session.item?.id, ':${two.relPath}');
      expect(engine.loads, [
        media(one.relPath),
      ], reason: 'the track it moved on to is not loaded again');
      expect(engine.next, media(three.relPath));

      engine.advance();
      await settle(tester);
      expect(player.track, three);
      expect(engine.next, isNull, reason: 'the end of the queue');

      await player.stop();
      await tester.pump();
    });

    testWidgets('changing the queue changes the track queued', (tester) async {
      queue.playFrom([one, two], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);

      queue.playNext(three);
      await tester.pump();
      expect(engine.next, media(three.relPath));

      queue.cycleRepeat(); // all
      queue.cycleRepeat(); // one
      await tester.pump();
      expect(queue.repeat, MusicRepeatMode.one);
      expect(
        engine.next,
        media(one.relPath),
        reason: 'repeat one plays it again',
      );

      await player.stop();
      await tester.pump();
    });

    testWidgets('a chapter-end timer queues nothing until it is off', (
      tester,
    ) async {
      queue.playFrom([one, two], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);

      player.sleepAt(const Duration(seconds: 5));
      expect(engine.next, isNull);

      player.cancelSleep();
      expect(engine.next, media(two.relPath));

      await player.stop();
      await tester.pump();
    });

    testWidgets('a track the engine could not move on to loads as before', (
      tester,
    ) async {
      queue.playFrom([one, two], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);

      // An engine drops a queued track that cannot start and ends the one
      // before, as if nothing had been queued.
      engine.complete();
      await settle(tester);

      expect(player.track, two);
      expect(engine.loads, [media(one.relPath), media(two.relPath)]);

      await player.stop();
      await tester.pump();
    });

    testWidgets('the next track\'s leveling is read ahead and applied', (
      tester,
    ) async {
      final reads = <String>[];
      player.dispose();
      player = makePlayer(
        replayGainMode: ValueNotifier(ReplayGainMode.track),
        gainOf: (track) async {
          reads.add(track.relPath);
          return track == two ? const MusicGain(trackGainDb: -20) : null;
        },
      );
      canAutoplay = true;
      queue.playFrom([one, two], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);
      expect(reads, [one.relPath, two.relPath]);
      expect(engine.volumes.last, 1);

      engine.advance();
      await settle(tester);

      expect(engine.volumes.last, closeTo(0.1, 1e-9));
      expect(reads, [one.relPath, two.relPath], reason: 'read once');

      await player.stop();
      await tester.pump();
    });

    testWidgets(
      'live playNext updates engine prefetch and advances without a gap',
      (tester) async {
        const three = MusicTrack(relPath: 'Music/three.mp3', title: 'Three');
        canAutoplay = true;
        queue.playFrom([one, two], one);
        player.open(media(one.relPath), 'one.mp3');
        await settle(tester);
        expect(engine.next, media(two.relPath));

        queue.playNext(three);
        await tester.pump();
        expect(engine.next, media(three.relPath));

        engine.advance();
        await settle(tester);

        expect(player.track, three);
        expect(engine.loads, [media(one.relPath)]);
        expect(engine.next, media(two.relPath));

        await player.stop();
        await tester.pump();
      },
    );

    testWidgets(
      'playQueueCurrent reloads only when current entryId changed (T-08)',
      (tester) async {
        const three = MusicTrack(relPath: 'Music/three.mp3', title: 'Three');
        canAutoplay = true;
        queue.playFrom([one, two], one);
        queue.addToQueue(three);
        player.open(media(one.relPath), 'one.mp3');
        await settle(tester);
        expect(engine.loads.length, 1);

        // Clearing queue + undo leaves current entryId unchanged -> no reload.
        queue.clearQueue();
        queue.undo();
        player.playQueueCurrent();
        await settle(tester);
        expect(engine.loads.length, 1);

        // Jumping to a queued track changes current entryId -> loads it.
        queue.jumpToQueued(0);
        player.playQueueCurrent();
        await settle(tester);
        expect(engine.loads.length, 2);
        expect(player.track, three);

        await player.stop();
        await tester.pump();
      },
    );
  });

  // #4766: the music engine is the player's own, made once and kept.
  testWidgets('every track plays in the one engine, let go with the player', (
    tester,
  ) async {
    var made = 0;
    player.dispose();
    player = MusicPlayerController(
      queue: queue,
      canAutoplay: () => true,
      mediaUrl: media,
      mediaSession: session,
      longAudioSpeed: ValueNotifier(1.0),
      setLongAudioSpeed: (_) async {},
      engine: () {
        made++;
        return engine;
      },
    );
    queue.playFrom([one, two], one);
    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);
    player.next();
    await settle(tester);

    expect(made, 1);
    expect(engine.loads, [media(one.relPath), media(two.relPath)]);
    expect(player.player, same(engine));

    await player.stop();
    await tester.pump();
    expect(engine.unloads, 1);
    expect(player.player, isNull);

    player.dispose();
    expect(engine.disposed, isTrue);
    player = makePlayer();
  });

  testWidgets('a track that cannot load says why', (tester) async {
    engine.failLoad = true;
    queue.playFrom([one, two], one);
    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);

    expect(player.player, isNull);
    expect(player.loading, isFalse);
    expect(player.error, Errors.unsupportedAudioFormat);
  });

  testWidgets('a load the Quark refused gives the Quark\'s reason', (
    tester,
  ) async {
    player.dispose();
    player = makePlayer(
      withEngine: _RefusingEngine('That file is no longer on the Quark.'),
    );
    queue.playFrom([one, two], one);
    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);

    expect(player.error, 'That file is no longer on the Quark.');
  });

  group('volume leveling (#4765)', () {
    const gains = {
      'Music/one.mp3': MusicGain(trackGainDb: -20, albumGainDb: -6),
      'Music/two.mp3': MusicGain(trackGainDb: 6),
    };
    late ValueNotifier<ReplayGainMode> mode;
    late ValueNotifier<double> volume;
    late List<String> reads;

    setUp(() {
      player.dispose();
      mode = ValueNotifier(ReplayGainMode.track);
      volume = ValueNotifier(1.0);
      reads = [];
      player = makePlayer(
        replayGainMode: mode,
        volume: volume,
        gainOf: (track) async {
          reads.add(track.relPath);
          return gains[track.relPath];
        },
      );
    });

    testWidgets('sets each track to its leveled volume before it plays', (
      tester,
    ) async {
      canAutoplay = true;
      queue.playFrom([one, two], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);

      expect(engine.volumes.last, closeTo(0.1, 1e-9));
      expect(engine.playCalls, 1);

      player.next();
      await settle(tester);
      expect(
        engine.volumes.last,
        1,
        reason: 'a quiet track is never turned up past full volume',
      );
      expect(reads, ['Music/one.mp3', 'Music/two.mp3']);

      await player.stop();
      await tester.pump();
    });

    testWidgets('a change of mode applies to the track playing', (
      tester,
    ) async {
      mode.value = ReplayGainMode.off;
      queue.playFrom([one, two], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);
      expect(reads, isEmpty, reason: 'off reads nothing');

      mode.value = ReplayGainMode.album;
      await settle(tester);
      expect(engine.volumes.last, closeTo(0.5012, 1e-4));

      mode.value = ReplayGainMode.off;
      await settle(tester);
      expect(engine.volumes.last, 1);
      expect(reads, ['Music/one.mp3']);

      await player.stop();
      await tester.pump();
    });

    testWidgets('unmuting goes back to the leveled volume', (tester) async {
      queue.playFrom([one, two], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);

      player.toggleMute();
      await settle(tester);
      expect(player.muted, isTrue);
      expect(engine.volumes.last, 0);

      player.toggleMute();
      await settle(tester);
      expect(engine.volumes.last, closeTo(0.1, 1e-9));

      await player.stop();
      await tester.pump();
    });

    testWidgets('the volume level scales the leveled volume (#6087)', (
      tester,
    ) async {
      queue.playFrom([one, two], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);

      player.setVolume(0.5);
      await settle(tester);

      expect(volume.value, 0.5, reason: 'kept on the device');
      expect(player.volume, 0.5);
      expect(engine.volumes.last, closeTo(0.05, 1e-9));

      await player.stop();
      await tester.pump();
    });

    testWidgets('muting keeps the level, and changing it unmutes', (
      tester,
    ) async {
      queue.playFrom([one, two], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);
      player.setVolume(0.6);
      await settle(tester);

      player.toggleMute();
      await settle(tester);
      expect(player.muted, isTrue);
      expect(player.volume, 0.6);
      expect(engine.volumes.last, 0);

      player.volumeUp();
      await settle(tester);
      expect(player.muted, isFalse);
      expect(player.volume, closeTo(0.7, 1e-9));
      expect(engine.volumes.last, closeTo(0.07, 1e-9));

      await player.stop();
      await tester.pump();
    });

    testWidgets('a level of 0 reads as muted, and unmuting is heard', (
      tester,
    ) async {
      queue.playFrom([one, two], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);
      player.setVolume(0.1);
      await settle(tester);

      player.volumeDown();
      await settle(tester);
      expect(player.volume, 0);
      expect(player.muted, isTrue);
      expect(engine.volumes.last, 0);

      player.volumeDown();
      await settle(tester);
      expect(player.volume, 0, reason: 'never below 0');

      player.toggleMute();
      await settle(tester);
      expect(player.muted, isFalse);
      expect(player.volume, MusicPlayerController.unmuteVolume);

      await player.stop();
      await tester.pump();
    });

    testWidgets('volume up stops at full', (tester) async {
      queue.playFrom([one, two], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);

      player.volumeUp();
      await settle(tester);

      expect(player.volume, 1);
      expect(engine.volumes.last, closeTo(0.1, 1e-9));

      await player.stop();
      await tester.pump();
    });

    testWidgets('a failed read plays the track unleveled', (tester) async {
      player.dispose();
      player = makePlayer(
        replayGainMode: mode,
        gainOf: (track) async => throw Exception('offline'),
      );
      queue.playFrom([one], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);

      expect(player.player, isNotNull);
      expect(engine.volumes.where((v) => v != 1), isEmpty);

      await player.stop();
      await tester.pump();
    });
  });

  testWidgets(
    'gives the engine the equalizer, and every change to it (#4766)',
    (tester) async {
      player.dispose();
      final equalizer = ValueNotifier(EqualizerSettings.off);
      final bassy = EqualizerSettings(
        enabled: true,
        gainsDb: EqualizerPreset.moreBass.gainsDb,
      );
      player = makePlayer(equalizer: equalizer);
      equalizer.value = bassy;
      expect(engine.equalizers, isEmpty, reason: 'no engine yet');

      queue.playFrom([one, two], one);
      player.open(media(one.relPath), 'one.mp3');
      await settle(tester);
      expect(engine.equalizers, [bassy]);

      equalizer.value = EqualizerSettings.off;
      await tester.pump();
      expect(engine.equalizers, [bassy, EqualizerSettings.off]);

      await player.stop();
      await tester.pump();
      player.dispose();
      equalizer.value = bassy;
      expect(engine.equalizers, hasLength(2), reason: 'not after dispose');
      player = makePlayer();
    },
  );

  group('folder audiobook playback (#4932)', () {
    const manifest = AudiobookManifest(
      relPath: 'Audiobooks/Dune',
      title: 'Dune',
      authors: ['Frank Herbert'],
      isFolder: true,
      hasCover: true,
      duration: Duration(minutes: 30),
      tracks: [
        AudiobookTrack(
          relPath: 'Audiobooks/Dune/01.mp3',
          title: 'Chapter 1',
          start: Duration.zero,
          duration: Duration(minutes: 10),
        ),
        AudiobookTrack(
          relPath: 'Audiobooks/Dune/02.mp3',
          title: 'Chapter 2',
          start: Duration(minutes: 10),
          duration: Duration(minutes: 10),
        ),
        AudiobookTrack(
          relPath: 'Audiobooks/Dune/03.mp3',
          title: 'Chapter 3',
          start: Duration(minutes: 20),
          duration: Duration(minutes: 10),
        ),
      ],
      chapters: [
        AudiobookChapter(
          title: 'Chapter 1',
          trackIndex: 0,
          start: Duration.zero,
          bookPosition: Duration.zero,
          duration: Duration(minutes: 10),
        ),
        AudiobookChapter(
          title: 'Chapter 2',
          trackIndex: 1,
          start: Duration.zero,
          bookPosition: Duration(minutes: 10),
          duration: Duration(minutes: 10),
        ),
        AudiobookChapter(
          title: 'Chapter 3',
          trackIndex: 2,
          start: Duration.zero,
          bookPosition: Duration(minutes: 20),
          duration: Duration(minutes: 10),
        ),
      ],
    );

    testWidgets(
      'restores aggregate resume position across files, advances seamlessly, '
      'and jumps across chapter files',
      (tester) async {
        final loads = <String>[];
        final saves = <(String, Duration, Duration)>[];
        player.dispose();
        player = makePlayer(
          loadPosition: (relPath, {serial}) async {
            loads.add(relPath);
            // 15 min into the 30 min book = 5 min into track 2 (index 1).
            return const PlaybackPosition(
              position: Duration(minutes: 15),
              duration: Duration(minutes: 30),
            );
          },
          savePosition:
              (relPath, {serial, required position, required duration}) async {
                saves.add((relPath, position, duration));
                return PlaybackPosition(position: position, duration: duration);
              },
        );
        engine.duration = const Duration(minutes: 10);
        canAutoplay = true;
        // Shuffle on before opening must be turned off for deterministic order.
        queue.toggleShuffle();
        expect(queue.shuffle, isTrue);

        await player.openAudiobook(manifest);
        await settle(tester);

        expect(loads, ['Audiobooks/Dune']);
        expect(queue.shuffle, isFalse);
        expect(player.isLongAudio, isTrue);
        expect(player.audiobook, same(manifest));
        expect(player.track?.relPath, 'Audiobooks/Dune/02.mp3');
        expect(engine.seeks.last, const Duration(minutes: 5));
        expect(player.bookPosition, const Duration(minutes: 15));
        expect(player.bookDuration, const Duration(minutes: 30));
        expect(player.progress, closeTo(0.5, 1e-6));
        expect(engine.next, media('Audiobooks/Dune/03.mp3'));

        // Gapless advance from track 2 to track 3 keeps book resume alive.
        engine.advance();
        await settle(tester);
        expect(player.track?.relPath, 'Audiobooks/Dune/03.mp3');
        expect(player.audiobook, same(manifest));
        expect(player.isLongAudio, isTrue);
        expect(player.bookPosition, const Duration(minutes: 20));

        // Seeking across files jumps back to chapter 1 (track 0) at 2:00.
        await player.seekAudiobook(const Duration(minutes: 2));
        await settle(tester);
        expect(player.track?.relPath, 'Audiobooks/Dune/01.mp3');
        expect(engine.seeks.last, const Duration(minutes: 2));
        expect(player.bookPosition, const Duration(minutes: 2));

        // Closing flushes aggregate progress under the folder path.
        await player.close();
        await settle(tester);
        expect(
          saves.any(
            (s) =>
                s.$1 == 'Audiobooks/Dune' &&
                s.$3 == const Duration(minutes: 30),
          ),
          isTrue,
        );
      },
    );
  });

  group('display kiosk speaker (#5466)', () {
    late FakeKioskSpeaker speaker;

    setUp(() {
      speaker = FakeKioskSpeaker(SpeakerOutput.connected);
      player.dispose();
      player = makePlayer(speaker: speaker);
    });

    testWidgets('play is refused while no speaker is connected', (
      tester,
    ) async {
      speaker.output.value = SpeakerOutput.none;
      canAutoplay = true;
      queue.playFrom([one, two], one);

      player.togglePlay();
      await settle(tester);

      expect(engine.playCalls, 0);
      expect(player.isPlaying, isFalse);
      expect(player.error, Errors.noSpeaker);
    });

    testWidgets('an ordinary device is never guarded', (tester) async {
      speaker.output.value = SpeakerOutput.unguarded;
      canAutoplay = true;
      queue.playFrom([one, two], one);

      player.togglePlay();
      await settle(tester);

      expect(engine.playCalls, 1);
      expect(player.error, isNull);
    });

    testWidgets('the speaker going away pauses, and coming back does not '
        'resume', (tester) async {
      canAutoplay = true;
      queue.playFrom([one, two], one);
      player.togglePlay();
      await settle(tester);
      expect(player.isPlaying, isTrue);

      speaker.output.value = SpeakerOutput.none;
      await settle(tester);
      expect(player.isPlaying, isFalse);
      expect(player.error, Errors.speakerDisconnected);

      final plays = engine.playCalls;
      speaker.output.value = SpeakerOutput.connected;
      await settle(tester);
      expect(player.isPlaying, isFalse);
      expect(engine.playCalls, plays);

      player.togglePlay();
      await settle(tester);
      expect(player.isPlaying, isTrue);
      expect(player.error, isNull);
    });

    testWidgets('the chime event plays the chime on a kiosk only', (
      tester,
    ) async {
      final events = StreamController<FileEvent>.broadcast();
      addTearDown(events.close);
      player.dispose();
      player = makePlayer(speaker: speaker, events: events.stream);
      await player.start();
      const chime = FileEvent(kind: 'bluetooth_chime', path: '');

      events.add(chime);
      await tester.pump();
      expect(speaker.chimes, 1);

      speaker.output.value = SpeakerOutput.unguarded;
      events.add(chime);
      await tester.pump();
      expect(speaker.chimes, 1);
    });
  });
}

/// A [KioskSpeaker] whose output a test sets.
class FakeKioskSpeaker implements KioskSpeaker {
  FakeKioskSpeaker(SpeakerOutput initial) : output = ValueNotifier(initial);

  @override
  final ValueNotifier<SpeakerOutput> output;

  int chimes = 0;

  @override
  Future<void> chime() async => chimes++;
}

/// An engine whose every load the Quark refused with [message].
class _RefusingEngine extends FakeMusicEngine {
  _RefusingEngine(this.message);

  final String message;

  @override
  Future<void> load(Uri source) async {
    loads.add(source);
    throw MusicLoadException(message);
  }
}
