import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_lyrics.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/pages/audio_player_page.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/now_playing_reporter.dart';
import 'package:quark/services/play_history_reporter.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../support/fake_video_player_platform.dart';

/// #2002, audio side: opened straight from its URL on web, the page called
/// play() with no user gesture behind it. The browser rejected it, the
/// controller went erroneous, and the play button did nothing from then on.
void main() {
  final url = Uri.parse('http://quark.test/api/v0/files/download?token=t');

  PlayHistoryReporter silentHistory(String? serial, String relPath) =>
      PlayHistoryReporter(
        serial: serial,
        relPath: relPath,
        record: ({required serial, required relPath}) async {},
      );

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
    final platform = FakeVideoPlayerPlatform(rejectPlay: true);
    VideoPlayerPlatform.instance = platform;

    await pumpPage(
      tester,
      AudioPlayerPage(url: url, name: 'song.mp3', canAutoplay: () => false),
    );

    expect(platform.playCalls, 0);

    await tester.tap(find.byIcon(Icons.play_arrow));
    await tester.pump(const Duration(milliseconds: 50));
    expect(platform.playCalls, 1);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('after a user gesture, starts playing', (tester) async {
    final platform = FakeVideoPlayerPlatform();
    VideoPlayerPlatform.instance = platform;

    await pumpPage(
      tester,
      AudioPlayerPage(url: url, name: 'song.mp3', canAutoplay: () => true),
    );

    expect(platform.playCalls, 1);

    await tester.pumpWidget(const SizedBox());
  });

  // #3728: Download says it downloaded, as the other viewers do (#3160).
  testWidgets('Download reports the saved file', (tester) async {
    VideoPlayerPlatform.instance = FakeVideoPlayerPlatform();
    final saves = <(String, String?, String?)>[];
    saveViewedFile = (path, {serial, fileName, strip}) async {
      saves.add((path, serial, fileName));
      return (savedAt: '/home/me/$fileName', locationKept: false);
    };
    addTearDown(() => saveViewedFile = FilesService.saveFile);

    await pumpPage(
      tester,
      AudioPlayerPage(
        url: Uri.http('quark.test', '/api/v0/files/download', {
          'filePath': 'Music/song.mp3',
          'serial': 'USB1',
        }),
        name: 'song.mp3',
        canAutoplay: () => false,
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
          clear: () async {},
        ),
        playHistoryReporter: silentHistory,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('audio_player_download')));
    await tester.pump();
    await tester.pump();

    expect(saves, [('Music/song.mp3', 'USB1', 'song.mp3')]);
    expect(find.text('Downloaded song.mp3'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // #4720: the player tells the Quark what it plays, for a photo frame, and
  // that it stopped when it closes.
  testWidgets('reports the track it plays, and clears it on close', (
    tester,
  ) async {
    VideoPlayerPlatform.instance = FakeVideoPlayerPlatform();
    final reports = <(String?, String, bool)>[];
    var cleared = 0;

    await pumpPage(
      tester,
      AudioPlayerPage(
        url: Uri.http('quark.test', '/api/v0/files/download', {
          'filePath': 'Music/song.mp3',
          'serial': 'USB1',
        }),
        name: 'song.mp3',
        canAutoplay: () => true,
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
        playHistoryReporter: silentHistory,
      ),
    );

    expect(reports, contains(('USB1', 'Music/song.mp3', false)));

    await tester.pumpWidget(const SizedBox());
    expect(cleared, 1);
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
    late FakeVideoPlayerPlatform platform;
    late PlayQueueController queue;
    late List<(String?, String, bool)> reports;
    late int cleared;
    late List<MusicTrack> changes;
    late StreamController<FileEvent> events;
    late List<(String, String?)> lyricsAsked;

    Uri media(String relPath, {String? serial}) => Uri.http(
      'quark.test',
      '/api/v0/files/download',
      {'filePath': relPath, 'serial': ?serial},
    );

    Widget player({
      String relPath = 'Music/one.mp3',
      String name = 'one.mp3',
    }) => AudioPlayerPage(
      url: media(relPath),
      name: name,
      canAutoplay: () => true,
      queue: queue,
      mediaUrl: media,
      onTrackChanged: changes.add,
      events: events.stream,
      fetchLyrics: ({required relPath, serial}) async {
        lyricsAsked.add((relPath, serial));
        return MusicLyrics(
          source: 'lrc',
          synced: true,
          lines: [(time: Duration.zero, text: 'Lyrics of $relPath')],
        );
      },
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
      playHistoryReporter: silentHistory,
    );

    setUp(() {
      platform = FakeVideoPlayerPlatform();
      VideoPlayerPlatform.instance = platform;
      queue = PlayQueueController(owner: () => 'ann');
      reports = [];
      cleared = 0;
      changes = [];
      events = StreamController<FileEvent>.broadcast();
      lyricsAsked = [];
    });

    tearDown(() => events.close());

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

      await tester.pumpWidget(const SizedBox());
    });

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
      expect(platform.created, 2);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a command for another track is left alone', (tester) async {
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
      expect(platform.created, 1);
      expect(platform.pauseCalls, pauses);
      expect(platform.playCalls, plays);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('next plays the queue\'s next track and reports it', (
      tester,
    ) async {
      queue.playFrom([one, two], one);
      await pumpPage(tester, player());
      expect(platform.created, 1);

      await tester.tap(find.byKey(const ValueKey('music_queue_next')));
      await pumpPage(tester, player());

      expect(platform.created, 2);
      expect(changes, [two]);
      expect(queue.current, two);
      expect(find.text('Two'), findsWidgets);
      expect(reports.last, ('USB1', 'Music/two.mp3', false));
      expect(cleared, 0, reason: 'the report moves on, never cleared');
      final next = tester.widget<IconButton>(
        find.byKey(const ValueKey('music_queue_next')),
      );
      expect(next.onPressed, isNull, reason: 'the end of the queue');

      await tester.pumpWidget(const SizedBox());
      expect(cleared, 1);
    });

    testWidgets('moves on by itself when a track ends, and stops at the end', (
      tester,
    ) async {
      queue.playFrom([one, two], one);
      await pumpPage(tester, player());

      platform.complete();
      await pumpPage(tester, player());
      expect(changes, [two]);
      expect(platform.created, 2);

      platform.complete();
      await pumpPage(tester, player());
      expect(platform.created, 2, reason: 'nothing after the last track');
      expect(queue.current, two);

      await tester.pumpWidget(const SizedBox());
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

      expect(platform.created, 1);
      expect(platform.seeks.last, Duration.zero);
      expect(platform.playCalls, greaterThan(plays));
      expect(changes, isEmpty);

      await tester.pumpWidget(const SizedBox());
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

      await tester.pumpWidget(const SizedBox());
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

      await tester.pumpWidget(const SizedBox());
    });
  });

  // #3284: play history posts once playback crosses 30s (or half of a short
  // track), resets on track switch and repeat-one replay.
  group('play history reporting', () {
    testWidgets('posts once at 30s on long track and resets on switch', (
      tester,
    ) async {
      final platform = FakeVideoPlayerPlatform(
        duration: const Duration(minutes: 3),
      );
      VideoPlayerPlatform.instance = platform;
      final queue = PlayQueueController(owner: () => 'ann');
      const one = MusicTrack(relPath: 'Music/one.mp3', title: 'One');
      const two = MusicTrack(
        relPath: 'Music/two.mp3',
        serial: 'USB1',
        title: 'Two',
      );
      queue.playFrom([one, two], one);
      final recorded = <(String?, String)>[];

      Uri media(String relPath, {String? serial}) => Uri.http(
        'quark.test',
        '/api/v0/files/download',
        {'filePath': relPath, 'serial': ?serial},
      );

      await pumpPage(
        tester,
        AudioPlayerPage(
          url: media(one.relPath),
          name: 'one.mp3',
          canAutoplay: () => true,
          queue: queue,
          mediaUrl: media,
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
            clear: () async {},
          ),
          playHistoryReporter: (serial, relPath) => PlayHistoryReporter(
            serial: serial,
            relPath: relPath,
            record: ({required serial, required relPath}) async {
              recorded.add((serial, relPath));
            },
          ),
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

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('uses half duration on short track and resets on repeat-one', (
      tester,
    ) async {
      final platform = FakeVideoPlayerPlatform(
        duration: const Duration(seconds: 40),
      );
      VideoPlayerPlatform.instance = platform;
      final queue = PlayQueueController(owner: () => 'ann');
      const short = MusicTrack(relPath: 'Music/short.mp3', title: 'Short');
      queue.playFrom([short], short);
      queue.cycleRepeat(); // all
      queue.cycleRepeat(); // one
      expect(queue.repeat, MusicRepeatMode.one);
      final recorded = <(String?, String)>[];

      await pumpPage(
        tester,
        AudioPlayerPage(
          url: Uri.http('quark.test', '/api/v0/files/download', {
            'filePath': short.relPath,
          }),
          name: 'short.mp3',
          canAutoplay: () => true,
          queue: queue,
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
            clear: () async {},
          ),
          playHistoryReporter: (serial, relPath) => PlayHistoryReporter(
            serial: serial,
            relPath: relPath,
            record: ({required serial, required relPath}) async {
              recorded.add((serial, relPath));
            },
          ),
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

      await tester.pumpWidget(const SizedBox());
    });
  });
}
