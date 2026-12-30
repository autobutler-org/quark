import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/audio_bookmarks_controller.dart';
import 'package:quark/controllers/audio_edit_controller.dart';
import 'package:quark/controllers/audio_waveform_controller.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/audiobook_manifest.dart';
import 'package:quark/models/job.dart';
import 'package:quark/models/music_lyrics.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/pages/audio_player_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/now_playing_reporter.dart';
import 'package:quark/services/play_history_reporter.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/widgets/layout/music_player_bar_host.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_music_engine.dart';
import '../support/pump.dart';

/// #2002, audio side: opened straight from its URL on web, the page called
/// play() with no user gesture behind it. The browser rejected it, the
/// controller went erroneous, and the play button did nothing from then on.
void main() {
  final url = Uri.http('quark.test', '$apiBasePath/files/download', {
    'filePath': 'Music/song.mp3',
  });

  NowPlayingReporter silentReporter(String? serial, String relPath) =>
      NowPlayingReporter(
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
        clear: () async {},
      );

  PlayHistoryReporter silentHistory(String? serial, String relPath) =>
      PlayHistoryReporter(
        serial: serial,
        relPath: relPath,
        record: ({required serial, required relPath}) async {},
      );

  /// A player of its own, let go when the test ends.
  MusicPlayerController playerFor(
    WidgetTester tester, {
    required bool Function() canAutoplay,
    NowPlayingReporter Function(String? serial, String relPath)? reporter,
    PlayHistoryReporter Function(String? serial, String relPath)? history,
    PlayQueueController? queue,
    Uri Function(String relPath, {String? serial})? mediaUrl,
    FakeMusicEngine? engine,
  }) {
    final player = MusicPlayerController(
      engine: engine == null ? null : () => engine,
      queue: queue ?? PlayQueueController(owner: () => 'ann'),
      canAutoplay: canAutoplay,
      nowPlayingReporter: reporter ?? silentReporter,
      playHistoryReporter: history ?? silentHistory,
      mediaUrl: mediaUrl,
    );
    addTearDown(player.dispose);
    return player;
  }

  /// Stops [player] and lets its timers go, then takes the page down: the
  /// music outlives the page, and a test must not leave it playing.
  Future<void> finish(WidgetTester tester, MusicPlayerController player) async {
    await player.stop();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(MaterialApp(home: page));
    // Bounded pumps: the progress bar animates, so pumpAndSettle never ends.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('without a user gesture, stays paused and playable', (
    tester,
  ) async {
    final platform = FakeMusicEngine(rejectPlay: true);
    final player = playerFor(
      tester,
      canAutoplay: () => false,
      engine: platform,
    );

    await pumpPage(
      tester,
      AudioPlayerPage(url: url, name: 'song.mp3', player: player),
    );

    expect(platform.playCalls, 0);

    await tester.tap(find.byIcon(Icons.play_arrow));
    await tester.pump(const Duration(milliseconds: 50));
    expect(platform.playCalls, 1);

    await finish(tester, player);
  });

  testWidgets('after a user gesture, starts playing', (tester) async {
    final platform = FakeMusicEngine();
    final player = playerFor(tester, canAutoplay: () => true, engine: platform);

    await pumpPage(
      tester,
      AudioPlayerPage(url: url, name: 'song.mp3', player: player),
    );

    expect(platform.playCalls, 1);

    await finish(tester, player);
  });

  // The mini bar sits above the page, so telling it about the track while the
  // page is being built lost the message, and the bar never moved again (#5743).
  testWidgets('the mini bar gives way to the page, and shows its track after', (
    tester,
  ) async {
    const last = MusicTrack(relPath: 'Music/last.mp3', title: 'Last');
    final player = playerFor(
      tester,
      canAutoplay: () => true,
      engine: FakeMusicEngine(),
      // As restored from the last visit: queued, with nothing playing.
      queue: PlayQueueController(owner: () => 'ann')..playOne(last),
    );
    final bar = find.byKey(const ValueKey('music_player_bar'));
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => MusicPlayerBarHost(
          player: player,
          onOpen: (_) {},
          voice: ChatVoicePlayerController.instance,
          onOpenVoice: (_) {},
          rooms: ChatRoomController.instance,
          onOpenRoom: (_) {},
          onChooseMicrophone: () {},
          video: VideoWindowController.instance,
          child: child!,
        ),
        home: Builder(
          builder: (home) {
            context = home;
            return const SizedBox();
          },
        ),
      ),
    );
    expect(bar, findsOneWidget);

    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              AudioPlayerPage(url: url, name: 'song.mp3', player: player),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);
    expect(bar, findsNothing);

    Navigator.of(context).pop();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      find.descendant(of: bar, matching: find.text('song.mp3')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: bar, matching: find.byTooltip('Pause')),
      findsOneWidget,
    );

    await finish(tester, player);
  });

  // #3728: Download says it downloaded, as the other viewers do (#3160).
  testWidgets('Download reports the saved file', (tester) async {
    final player = playerFor(tester, canAutoplay: () => false);
    final saves = <(String, String?, String?)>[];
    saveViewedFile = (path, {serial, fileName, strip}) async {
      saves.add((path, serial, fileName));
      return (savedAt: '/home/me/$fileName', locationKept: false);
    };
    addTearDown(() => saveViewedFile = FilesService.saveFile);

    await pumpPage(
      tester,
      AudioPlayerPage(
        url: Uri.http('quark.test', '$apiBasePath/files/download', {
          'filePath': 'Music/song.mp3',
          'serial': 'USB1',
        }),
        name: 'song.mp3',
        player: player,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('audio_player_download')));
    await tester.pump();
    await tester.pump();

    expect(saves, [('Music/song.mp3', 'USB1', 'song.mp3')]);
    expect(find.text('Downloaded song.mp3'), findsOneWidget);

    await finish(tester, player);
  });

  // #4720: the player tells the Quark what it plays, for a photo frame, and
  // that it stopped when it stops. #4764: closing the page is not stopping;
  // the music plays on under the mini bar.
  testWidgets('reports the track it plays, and clears it on stop, not close', (
    tester,
  ) async {
    final platform = FakeMusicEngine();
    final reports = <(String?, String, bool)>[];
    var cleared = 0;
    final player = playerFor(
      tester,
      canAutoplay: () => true,
      engine: platform,
      reporter: (serial, relPath) => NowPlayingReporter(
        serial: serial,
        relPath: relPath,
        report:
            ({
              required serial,
              required relPath,
              required positionMs,
              required durationMs,
              required paused,
            }) async => reports.add((serial, relPath, paused)),
        clear: () async => cleared++,
      ),
    );

    await pumpPage(
      tester,
      AudioPlayerPage(
        url: Uri.http('quark.test', '$apiBasePath/files/download', {
          'filePath': 'Music/song.mp3',
          'serial': 'USB1',
        }),
        name: 'song.mp3',
        player: player,
      ),
    );

    expect(reports, contains(('USB1', 'Music/song.mp3', false)));
    expect(player.isViewOpen, isTrue);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(cleared, 0, reason: 'closing the page leaves the music playing');
    expect(player.isViewOpen, isFalse);
    expect(player.player, isNotNull);
    expect(platform.loads.length, 1);

    await finish(tester, player);
    expect(cleared, 1);
    expect(player.player, isNull);
  });

  // #2983: the player plays through the queue, in place, and the report
  // follows it from track to track.
  group('play queue', () {
    const one = MusicTrack(relPath: 'Music/one.mp3', title: 'One');
    const two = MusicTrack(
      relPath: 'Music/two.mp3',
      serial: 'USB1',
      title: 'Two',
    );
    late FakeMusicEngine platform;
    late PlayQueueController queue;
    late MusicPlayerController musicPlayer;
    late StreamController<FileEvent> events;
    late List<(String, String?)> lyricsAsked;
    late List<(String?, String, bool)> reports;
    late int cleared;
    late List<MusicTrack> changes;

    Uri media(String relPath, {String? serial}) => Uri.http(
      'quark.test',
      '$apiBasePath/files/download',
      {'filePath': relPath, 'serial': ?serial},
    );

    Widget player({
      String relPath = 'Music/one.mp3',
      String name = 'one.mp3',
    }) => AudioPlayerPage(
      url: media(relPath),
      name: name,
      player: musicPlayer,
      onTrackChanged: changes.add,
      loadChapters: (relPath, {serial}) async => [
        if (relPath == 'Music/one.mp3') ...const [
          ChapterItem(start: Duration.zero, title: 'Prologue'),
          ChapterItem(start: Duration(seconds: 5), title: 'Part One'),
        ],
      ],
      fetchLyrics: ({required relPath, serial}) async {
        lyricsAsked.add((relPath, serial));
        return MusicLyrics(
          source: 'lrc',
          synced: true,
          lines: [(time: Duration.zero, text: 'Lyrics of $relPath')],
        );
      },
    );

    setUp(() {
      platform = FakeMusicEngine();
      queue = PlayQueueController(owner: () => 'ann');
      reports = [];
      cleared = 0;
      changes = [];
      events = StreamController<FileEvent>.broadcast();
      lyricsAsked = [];
      musicPlayer = MusicPlayerController(
        queue: queue,
        events: events.stream,
        canAutoplay: () => true,
        mediaUrl: media,
        engine: () => platform,
        playHistoryReporter: silentHistory,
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
              }) async => reports.add((serial, relPath, paused)),
          clear: () async => cleared++,
        ),
      );
    });

    tearDown(() {
      musicPlayer.dispose();
      return events.close();
    });

    // #4767: Lyrics shows the track's lyrics, and they move on with it.
    testWidgets('Lyrics shows the track\'s lyrics and follows the queue', (
      tester,
    ) async {
      queue.playFrom([one, two], one);
      await pumpPage(tester, player());
      expect(lyricsAsked, isEmpty);
      expect(
        find.byKey(const ValueKey('audio_player_lyrics_view')),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('audio_player_lyrics')));
      await pumpPage(tester, player());

      expect(lyricsAsked, [('Music/one.mp3', null)]);
      expect(find.text('Lyrics of Music/one.mp3'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('music_queue_next')));
      await pumpPage(tester, player());

      expect(lyricsAsked.last, ('Music/two.mp3', 'USB1'));
      expect(find.text('Lyrics of Music/two.mp3'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('audio_player_lyrics')));
      await pumpPage(tester, player());
      expect(
        find.byKey(const ValueKey('audio_player_lyrics_view')),
        findsNothing,
      );

      await finish(tester, musicPlayer);
    });

    // #3002: Lyrics opens as a full-height sheet with compact controls on
    // phones, and a side-by-side split on wide screens.
    testWidgets('Lyrics uses sheet on narrow viewport and split on wide', (
      tester,
    ) async {
      queue.playFrom([one, two], one);

      // Narrow phone viewport: full-height lyrics sheet + compact bar.
      setViewport(tester, narrowViewport);

      await pumpPage(tester, player());
      await tester.tap(find.byKey(const ValueKey('audio_player_lyrics')));
      await pumpPage(tester, player());

      expect(
        find.byKey(const ValueKey('music_player_lyrics_sheet')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('music_compact_playback_bar')),
        findsOneWidget,
      );
      expect(find.text('Lyrics of Music/one.mp3'), findsOneWidget);

      // Wide desktop viewport: side-by-side split with full controls.
      setViewport(tester, wideViewport);
      await pumpPage(tester, player());

      expect(
        find.byKey(const ValueKey('music_player_lyrics_split')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('music_compact_playback_bar')),
        findsNothing,
      );
      expect(find.text('Lyrics of Music/one.mp3'), findsOneWidget);

      await finish(tester, musicPlayer);
    });

    // #2984: a file's chapters show under the controls, the buttons move
    // between them, and they follow the queue.
    testWidgets(
      'the chapter row seeks between chapters and follows the queue',
      (tester) async {
        queue.playFrom([one, two], one);
        await pumpPage(tester, player());

        expect(find.text('Prologue'), findsOneWidget);
        expect(find.text('Chapter 1 of 2'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('music_chapter_bar_next')));
        await pumpPage(tester, player());
        expect(platform.seeks.last, const Duration(seconds: 5));

        await tester.tap(find.byKey(const ValueKey('music_chapter_bar_title')));
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(
          find.byKey(const ValueKey('video_chapter_list')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('chapter_list_tile_0')));
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(platform.seeks.last, Duration.zero);

        await tester.tap(find.byKey(const ValueKey('music_queue_next')));
        await pumpPage(tester, player());
        expect(
          find.byKey(const ValueKey('audio_player_chapter_bar')),
          findsNothing,
        );

        await finish(tester, musicPlayer);
      },
    );

    // A photo frame's play/pause and next (#4730), as the Quark sends them.
    FileEvent command(String action, MusicTrack track) => FileEvent(
      kind: 'music_command',
      path: '',
      data: {
        'action': action,
        'serial': track.serial,
        'relPath': track.relPath,
      },
    );

    testWidgets('a frame\'s play/pause and next act on the track playing', (
      tester,
    ) async {
      await musicPlayer.start();
      queue.playFrom([one, two], one);
      await pumpPage(tester, player());
      final plays = platform.playCalls;
      final pauses = platform.pauseCalls;

      events.add(command('toggle', one));
      await pumpPage(tester, player());
      expect(platform.pauseCalls, pauses + 1, reason: 'a playing track pauses');
      expect(platform.playCalls, plays);

      events.add(command('toggle', one));
      await pumpPage(tester, player());
      expect(platform.playCalls, plays + 1, reason: 'a paused track plays');

      events.add(command('next', one));
      await pumpPage(tester, player());
      expect(changes, [two]);
      expect(platform.loads.length, 2);

      await finish(tester, musicPlayer);
    });

    // #4764: the music outlives the page, and so does the frame's control.
    testWidgets('a frame\'s next reaches the player with its page closed', (
      tester,
    ) async {
      await musicPlayer.start();
      queue.playFrom([one, two], one);
      await pumpPage(tester, player());
      await tester.pumpWidget(const SizedBox());
      await tester.pump();

      events.add(command('next', one));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(queue.current, two);
      expect(platform.loads.length, 2);

      await finish(tester, musicPlayer);
    });

    testWidgets('a command for another track is left alone', (tester) async {
      await musicPlayer.start();
      queue.playFrom([one, two], one);
      await pumpPage(tester, player());
      final plays = platform.playCalls;
      final pauses = platform.pauseCalls;

      // The frame showed a track this player has moved on from, or one
      // playing on another of the account's devices.
      events.add(command('next', two));
      events.add(command('toggle', two));
      events.add(
        const FileEvent(
          kind: 'music_command',
          path: '',
          data: {
            'action': 'next',
            'serial': 'USB1',
            'relPath': 'Music/one.mp3',
          },
        ),
      );
      await pumpPage(tester, player());

      expect(changes, isEmpty);
      expect(platform.loads.length, 1);
      expect(platform.pauseCalls, pauses);
      expect(platform.playCalls, plays);

      await finish(tester, musicPlayer);
    });

    testWidgets('next plays the queue\'s next track and reports it', (
      tester,
    ) async {
      queue.playFrom([one, two], one);
      await pumpPage(tester, player());
      expect(platform.loads.length, 1);

      await tester.tap(find.byKey(const ValueKey('music_queue_next')));
      await pumpPage(tester, player());

      expect(platform.loads.length, 2);
      expect(changes, [two]);
      expect(queue.current, two);
      expect(find.text('Two'), findsWidgets);
      expect(reports.last, ('USB1', 'Music/two.mp3', false));
      expect(cleared, 0, reason: 'the report moves on, never cleared');
      final next = tester.widget<IconButton>(
        find.byKey(const ValueKey('music_queue_next')),
      );
      expect(next.onPressed, isNull, reason: 'the end of the queue');

      await musicPlayer.stop();
      expect(cleared, 1);
      await finish(tester, musicPlayer);
    });

    testWidgets('moves on by itself when a track ends, and stops at the end', (
      tester,
    ) async {
      queue.playFrom([one, two], one);
      await pumpPage(tester, player());

      platform.complete();
      await pumpPage(tester, player());
      expect(changes, [two]);
      expect(platform.loads.length, 2);

      platform.complete();
      await pumpPage(tester, player());
      expect(platform.loads.length, 2, reason: 'nothing after the last track');
      expect(queue.current, two);

      await finish(tester, musicPlayer);
    });

    testWidgets('repeat one plays the track again from the start', (
      tester,
    ) async {
      queue.playFrom([one, two], one);
      await pumpPage(tester, player());
      await tester.tap(find.byKey(const ValueKey('music_queue_repeat')));
      await tester.tap(find.byKey(const ValueKey('music_queue_repeat')));
      await tester.pump();
      expect(queue.repeat, MusicRepeatMode.one);
      final plays = platform.playCalls;

      platform.complete();
      await pumpPage(tester, player());

      expect(platform.loads.length, 1);
      expect(platform.seeks.last, Duration.zero);
      expect(platform.playCalls, greaterThan(plays));
      expect(changes, isEmpty);

      await finish(tester, musicPlayer);
    });

    testWidgets('previous at a track\'s start goes to the track before', (
      tester,
    ) async {
      const three = MusicTrack(relPath: 'Music/three.mp3', title: 'Three');
      queue.playFrom([one, three], three);
      await pumpPage(
        tester,
        player(relPath: 'Music/three.mp3', name: 'three.mp3'),
      );

      await tester.tap(find.byKey(const ValueKey('music_queue_previous')));
      await pumpPage(tester, player());

      expect(changes, [one]);
      expect(queue.current, one);

      await finish(tester, musicPlayer);
    });

    testWidgets('a file the queue is not on plays as a queue of one', (
      tester,
    ) async {
      queue.playFrom([one, two], one);
      queue.addToQueue(two);
      await pumpPage(
        tester,
        player(relPath: 'Downloads/other.mp3', name: 'other.mp3'),
      );

      expect(queue.current?.relPath, 'Downloads/other.mp3');
      expect(queue.upcoming(), isEmpty);
      expect(queue.queued, [two], reason: 'queued by hand stays queued');

      await tester.tap(find.byKey(const ValueKey('audio_player_queue')));
      await tester.pumpAndSettle();
      expect(find.text('Next in queue'), findsOneWidget);
      expect(find.text('Two'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('music_queue_clear')));
      await tester.pump();
      expect(queue.queued, isEmpty);

      await finish(tester, musicPlayer);
    });
  });

  // #3284: play history posts once playback crosses 30s (or half of a short
  // track), resets on track switch and repeat-one replay.
  group('play history reporting', () {
    Uri media(String relPath, {String? serial}) => Uri.http(
      'quark.test',
      '$apiBasePath/files/download',
      {'filePath': relPath, 'serial': ?serial},
    );

    testWidgets('posts once at 30s on long track and resets on switch', (
      tester,
    ) async {
      final platform = FakeMusicEngine(duration: const Duration(minutes: 3));
      final queue = PlayQueueController(owner: () => 'ann');
      const one = MusicTrack(relPath: 'Music/one.mp3', title: 'One');
      const two = MusicTrack(
        relPath: 'Music/two.mp3',
        serial: 'USB1',
        title: 'Two',
      );
      queue.playFrom([one, two], one);
      final recorded = <(String?, String)>[];
      final player = playerFor(
        tester,
        canAutoplay: () => true,
        queue: queue,
        engine: platform,
        mediaUrl: media,
        history: (serial, relPath) => PlayHistoryReporter(
          serial: serial,
          relPath: relPath,
          record: ({required serial, required relPath}) async {
            recorded.add((serial, relPath));
          },
        ),
      );

      await pumpPage(
        tester,
        AudioPlayerPage(
          url: media(one.relPath),
          name: 'one.mp3',
          player: player,
        ),
      );

      platform.position = const Duration(seconds: 29);
      await tester.pump(const Duration(milliseconds: 550));
      expect(recorded, isEmpty);

      platform.position = const Duration(seconds: 30);
      await tester.pump(const Duration(milliseconds: 550));
      expect(recorded, [(null, 'Music/one.mp3')]);

      platform.position = const Duration(seconds: 45);
      await tester.pump(const Duration(milliseconds: 550));
      expect(recorded, hasLength(1));

      platform.position = Duration.zero;
      await tester.tap(find.byKey(const ValueKey('music_queue_next')));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(recorded, hasLength(1));

      platform.position = const Duration(seconds: 30);
      await tester.pump(const Duration(milliseconds: 550));
      expect(recorded, [(null, 'Music/one.mp3'), ('USB1', 'Music/two.mp3')]);

      await finish(tester, player);
    });

    testWidgets('uses half duration on short track and resets on repeat-one', (
      tester,
    ) async {
      final platform = FakeMusicEngine(duration: const Duration(seconds: 40));
      final queue = PlayQueueController(owner: () => 'ann');
      const short = MusicTrack(relPath: 'Music/short.mp3', title: 'Short');
      queue.playFrom([short], short);
      queue.cycleRepeat(); // all
      queue.cycleRepeat(); // one
      expect(queue.repeat, MusicRepeatMode.one);
      final recorded = <(String?, String)>[];
      final player = playerFor(
        tester,
        canAutoplay: () => true,
        queue: queue,
        engine: platform,
        history: (serial, relPath) => PlayHistoryReporter(
          serial: serial,
          relPath: relPath,
          record: ({required serial, required relPath}) async {
            recorded.add((serial, relPath));
          },
        ),
      );

      await pumpPage(
        tester,
        AudioPlayerPage(
          url: media(short.relPath),
          name: 'short.mp3',
          player: player,
        ),
      );

      platform.position = const Duration(seconds: 19);
      await tester.pump(const Duration(milliseconds: 550));
      expect(recorded, isEmpty);

      platform.position = const Duration(seconds: 20);
      await tester.pump(const Duration(milliseconds: 550));
      expect(recorded, [(null, 'Music/short.mp3')]);

      platform.complete();
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(platform.seeks.last, Duration.zero);
      expect(recorded, hasLength(1));

      platform.position = const Duration(seconds: 20);
      await tester.pump(const Duration(milliseconds: 550));
      expect(recorded, hasLength(2));

      await finish(tester, player);
    });
  });

  // #4931: long audio gets the audiobook row: skips, a sleep timer, and
  // bookmarks kept on the Quark.
  group('audiobook controls', () {
    final bookUrl = Uri.http('quark.test', '$apiBasePath/files/download', {
      'filePath': 'Books/book.mp3',
    });
    late FakeMusicEngine platform;
    late MusicPlayerController musicPlayer;
    late List<MusicBookmarkItem> stored;
    late List<(String, Duration, String)> added;

    MusicPlayerController makePlayer() {
      final player = MusicPlayerController(
        queue: PlayQueueController(owner: () => 'ann'),
        canAutoplay: () => false,
        nowPlayingReporter: silentReporter,
        playHistoryReporter: silentHistory,
        loadPosition: (relPath, {serial}) async => const PlaybackPosition(),
        savePosition:
            (relPath, {serial, required position, required duration}) async =>
                const PlaybackPosition(),
        longAudioSpeed: ValueNotifier(1.0),
        setLongAudioSpeed: (_) async {},
        engine: () => platform,
      );
      addTearDown(player.dispose);
      return player;
    }

    AudioBookmarksController bookmarksFor(String relPath, String? serial) =>
        AudioBookmarksController(
          relPath: relPath,
          serial: serial,
          load: (relPath, {serial}) async => stored,
          add: (relPath, {serial, required position, note = ''}) async {
            added.add((relPath, position, note));
            final bookmark = MusicBookmarkItem(
              id: stored.length + 1,
              position: position,
              note: note,
            );
            stored = [...stored, bookmark];
            return bookmark;
          },
          delete: (id) async {},
        );

    Widget page({List<ChapterItem> chapters = const []}) => AudioPlayerPage(
      url: bookUrl,
      name: 'book.mp3',
      player: musicPlayer,
      loadChapters: (relPath, {serial}) async => chapters,
      bookmarksFor: bookmarksFor,
    );

    /// Lets a menu, dialog or sheet open or close.
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> tapKey(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(ValueKey(key)));
      await settle(tester);
    }

    setUp(() {
      platform = FakeMusicEngine(duration: const Duration(hours: 1));
      stored = [];
      added = [];
    });

    testWidgets('long audio has the row, music keeps its ten-second skips', (
      tester,
    ) async {
      musicPlayer = makePlayer();
      await pumpPage(tester, page());

      expect(
        find.byKey(const ValueKey('audio_player_audiobook_controls')),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.replay_10), findsNothing);
      await finish(tester, musicPlayer);

      platform = FakeMusicEngine();
      musicPlayer = makePlayer();
      await pumpPage(
        tester,
        AudioPlayerPage(
          url: url,
          name: 'song.mp3',
          player: musicPlayer,
          loadChapters: (relPath, {serial}) async => const [],
        ),
      );

      expect(
        find.byKey(const ValueKey('audio_player_audiobook_controls')),
        findsNothing,
      );
      expect(find.byIcon(Icons.replay_10), findsOneWidget);
      await finish(tester, musicPlayer);
    });

    testWidgets('a bookmark keeps its note, lists, and jumps back', (
      tester,
    ) async {
      musicPlayer = makePlayer();
      await pumpPage(tester, page());
      musicPlayer.seekTo(const Duration(minutes: 12));
      await settle(tester);

      await tapKey(tester, 'music_audiobook_add_bookmark');
      expect(find.text('Bookmark at 12:00'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('name_dialog_field')),
        'The map',
      );
      await tapKey(tester, 'name_dialog_submit');

      expect(added, [
        ('Books/book.mp3', const Duration(minutes: 12), 'The map'),
      ]);
      expect(
        find.byKey(const ValueKey('audio_player_bookmark_dialog')),
        findsNothing,
      );

      musicPlayer.seekTo(const Duration(minutes: 40));
      await settle(tester);
      await tapKey(tester, 'music_audiobook_bookmarks');
      expect(find.text('The map'), findsOneWidget);

      await tapKey(tester, 'music_bookmark_1');
      expect(platform.seeks.last, const Duration(minutes: 12));
      expect(find.text('The map'), findsNothing);

      await finish(tester, musicPlayer);
    });

    testWidgets('the sleep timer shows the time left', (tester) async {
      musicPlayer = makePlayer();
      await pumpPage(tester, page());

      await tapKey(tester, 'music_audiobook_sleep');
      await tapKey(tester, 'music_sleep_15');

      expect(musicPlayer.sleepTimerOn, isTrue);
      expect(find.text('15:00'), findsOneWidget);

      await tapKey(tester, 'music_audiobook_sleep');
      await tapKey(tester, 'music_sleep_off');
      expect(musicPlayer.sleepTimerOn, isFalse);

      await finish(tester, musicPlayer);
    });

    testWidgets('end of chapter sleeps at the next chapter\'s start', (
      tester,
    ) async {
      musicPlayer = makePlayer();
      await pumpPage(
        tester,
        page(
          chapters: const [
            ChapterItem(start: Duration.zero, title: 'One'),
            ChapterItem(start: Duration(minutes: 20), title: 'Two'),
          ],
        ),
      );
      musicPlayer.seekTo(const Duration(minutes: 5));
      await settle(tester);

      await tapKey(tester, 'music_audiobook_sleep');
      await tapKey(tester, 'music_sleep_chapter_end');

      expect(musicPlayer.sleepRemaining, const Duration(minutes: 15));
      expect(find.text('15:00'), findsOneWidget);

      await finish(tester, musicPlayer);
    });
  });

  // #4930: a voice memo is renamed and trimmed from the player.
  group('rename and trim', () {
    final memo = Uri.http('quark.test', '$apiBasePath/files/download', {
      'filePath': 'Memos/memo.m4a',
    });
    late StreamController<FileEvent> jobEvents;
    late JobsController jobs;
    late List<String> moves;
    late List<String> trims;
    late List<MusicTrack> changes;

    setUp(() {
      jobEvents = StreamController<FileEvent>.broadcast();
      jobs = JobsController(
        listJobs: ({required kinds}) async => const <Job>[],
        cancelJob: (id) async => throw UnimplementedError(),
        retryJob: (_) async {},
        events: () => jobEvents.stream,
        session: () => ValueNotifier('token'),
      )..start();
      moves = [];
      trims = [];
      changes = [];
    });

    tearDown(() async {
      jobs.dispose();
      await jobEvents.close();
    });

    Future<MusicPlayerController> pumpMemo(WidgetTester tester) async {
      final player = playerFor(tester, canAutoplay: () => false);
      final edit = AudioEditController(
        jobs: jobs,
        statFile: (path, {serial}) async =>
            throw const FilesRequestException(statusCode: 404, message: ''),
        moveFile:
            (oldPath, newPath, {oldDeviceSerial, newDeviceSerial}) async =>
                moves.add('$oldPath -> $newPath'),
        trimVideo: (relPath, {serial, required startMs, required endMs}) async {
          trims.add('$relPath $startMs-$endMs');
          return 7;
        },
      );
      addTearDown(edit.dispose);
      await pumpPage(
        tester,
        AudioPlayerPage(
          url: memo,
          name: 'memo.m4a',
          player: player,
          edit: edit,
          onTrackChanged: changes.add,
        ),
      );
      return player;
    }

    Future<void> choose(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(const ValueKey('audio_player_more')));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(ValueKey(key)));
      // The menu closes first and calls the item on the frame after.
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('Rename keeps the extension and plays on from the new name', (
      tester,
    ) async {
      final player = await pumpMemo(tester);

      await choose(tester, 'audio_player_rename');
      expect(find.text('Rename recording'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('name_dialog_field')),
        'groceries',
      );
      await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(moves, ['/Memos/memo.m4a -> /Memos/groceries.m4a']);
      expect(player.track?.relPath, 'Memos/groceries.m4a');
      expect(changes.last.relPath, 'Memos/groceries.m4a');
      expect(find.text('groceries.m4a'), findsWidgets);

      await finish(tester, player);
    });

    testWidgets('Trim shows the trim bar and saves the clip picked', (
      tester,
    ) async {
      final player = await pumpMemo(tester);
      expect(find.byKey(const ValueKey('audio_player_trim_bar')), findsNothing);

      await choose(tester, 'audio_player_trim');
      expect(find.byType(TrimBar), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('audio_player_trim_save')));
      await tester.pump();

      // The fake player is a minute long, and the bar starts on all of it.
      expect(trims, [
        'Memos/memo.m4a 0-${player.player!.value.duration.inMilliseconds}',
      ]);
      expect(find.byType(TrimBar), findsNothing);
      expect(find.byType(TrimProgress), findsOneWidget);

      await finish(tester, player);
    });

    testWidgets('Cancel hides the trim bar and saves nothing', (tester) async {
      final player = await pumpMemo(tester);

      await choose(tester, 'audio_player_trim');
      await tester.tap(find.byKey(const ValueKey('audio_player_trim_cancel')));
      await tester.pump();

      expect(find.byType(TrimBar), findsNothing);
      expect(trims, isEmpty);

      await finish(tester, player);
    });
  });

  // #4929: a recording with a waveform scrubs on it; one without keeps the
  // progress bar.
  group('waveform', () {
    final memo = Uri.http('quark.test', '$apiBasePath/files/download', {
      'filePath': 'Memos/memo.wav',
    });

    Future<FakeMusicEngine> pumpMemo(
      WidgetTester tester, {
      required Uint8List? kept,
    }) async {
      final platform = FakeMusicEngine();
      final player = playerFor(
        tester,
        canAutoplay: () => false,
        engine: platform,
      );
      final waveform = AudioWaveformController(
        fetch: (relPath, {serial}) async => kept,
        measure: (relPath, {serial, canceled}) async => null,
        upload: (relPath, peaks, {serial}) async {},
      );
      addTearDown(waveform.dispose);
      addTearDown(() => finish(tester, player));
      await pumpPage(
        tester,
        AudioPlayerPage(
          url: memo,
          name: 'memo.wav',
          player: player,
          loadChapters: (relPath, {serial}) async => const [],
          waveform: waveform,
        ),
      );
      return platform;
    }

    testWidgets('a tap on the waveform seeks there', (tester) async {
      final platform = await pumpMemo(
        tester,
        kept: Uint8List.fromList(List.filled(100, 128)),
      );

      expect(find.byType(MusicWaveformScrubber), findsOneWidget);
      expect(find.byType(Slider), findsNothing);
      final rect = tester.getRect(find.byKey(const ValueKey('music_waveform')));
      await tester.tapAt(rect.centerLeft + Offset(rect.width / 2, 0));
      await tester.pump();

      // The fake recording is ten seconds long.
      expect(platform.seeks.last.inMilliseconds, closeTo(5000, 200));
    });

    testWidgets('a file with no peaks keeps the progress bar', (tester) async {
      await pumpMemo(tester, kept: null);

      expect(find.byType(MusicWaveformScrubber), findsNothing);
      expect(find.byType(Slider), findsOneWidget);
    });
  });

  group('folder audiobook player (#4932)', () {
    testWidgets(
      'shows unified chapters across files, jumps between files, and hides '
      'single-file download and edit actions',
      (tester) async {
        const manifest = AudiobookManifest(
          relPath: 'Audiobooks/Dune',
          title: 'Dune',
          authors: ['Frank Herbert'],
          isFolder: true,
          duration: Duration(minutes: 20),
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
          ],
        );
        final player = playerFor(tester, canAutoplay: () => true);

        await pumpPage(
          tester,
          AudioPlayerPage(
            url: Uri.http('quark.test', '$apiBasePath/files/download', {
              'filePath': 'Audiobooks/Dune/01.mp3',
            }),
            name: 'Dune',
            audiobook: manifest,
            player: player,
          ),
        );

        expect(find.text('Dune'), findsOneWidget);
        expect(find.text('Chapter 1'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('audio_player_audiobook_controls')),
          findsOneWidget,
        );
        // Folder audiobooks hide single-file Download and Rename/Trim menu.
        expect(
          find.byKey(const ValueKey('audio_player_download')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('audio_player_more')), findsNothing);

        // Next chapter button jumps seamlessly to file 2.
        await tester.tap(find.byKey(const ValueKey('music_chapter_bar_next')));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(player.track?.relPath, 'Audiobooks/Dune/02.mp3');
        expect(find.text('Chapter 2'), findsOneWidget);

        await finish(tester, player);
      },
    );
  });
}
