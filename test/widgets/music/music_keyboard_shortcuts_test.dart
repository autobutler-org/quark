import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/classical_music_controller.dart';
import 'package:quark/controllers/music_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/music_playlist_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/controllers/smart_playlist_controller.dart';
import 'package:quark/models/classical_music.dart';
import 'package:quark/models/music_album.dart';
import 'package:quark/models/music_artist.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_status.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/models/smart_playlist.dart';
import 'package:quark/pages/audio_player_page.dart';
import 'package:quark/pages/classical_composer_page.dart';
import 'package:quark/pages/classical_work_page.dart';
import 'package:quark/pages/music_album_page.dart';
import 'package:quark/pages/music_artist_page.dart';
import 'package:quark/pages/music_page.dart';
import 'package:quark/pages/music_playlist_page.dart';
import 'package:quark/pages/smart_playlist_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/now_playing_reporter.dart';
import 'package:quark/services/play_history_reporter.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_music_engine.dart';
import '../../support/pump.dart';

const _one = MusicTrack(
  relPath: 'Music/one.mp3',
  title: 'One',
  artist: 'Miles Davis',
  albumArtist: 'Miles Davis',
  album: 'Kind of Blue',
  albumKey: 'kob',
);

const _two = MusicTrack(
  relPath: 'Music/two.mp3',
  title: 'Two',
  artist: 'Miles Davis',
  albumArtist: 'Miles Davis',
  album: 'Kind of Blue',
  albumKey: 'kob',
);

const _three = MusicTrack(
  relPath: 'Music/three.mp3',
  title: 'Three',
  artist: 'Miles Davis',
  albumArtist: 'Miles Davis',
  album: 'Kind of Blue',
  albumKey: 'kob',
);

Uri _mediaUrl(String relPath, {String? serial}) => Uri.http(
  'quark.test',
  '$apiBasePath/files/download',
  {'filePath': relPath, 'serial': ?serial},
);

NowPlayingReporter _silentReporter(String? serial, String relPath) =>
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

PlayHistoryReporter _silentHistory(String? serial, String relPath) =>
    PlayHistoryReporter(
      serial: serial,
      relPath: relPath,
      record: ({required serial, required relPath}) async {},
    );

Future<void> _sendQuestion(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.slash, character: '?');
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
}

Future<void> _sendShifted(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  int repeats = 0,
}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyDownEvent(key);
  for (var i = 0; i < repeats; i++) {
    await tester.sendKeyRepeatEvent(key);
  }
  await tester.sendKeyUpEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
}

void main() {
  late StreamController<FileEvent> events;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppSettings.instance.refreshInterval.value = 15;
    AppSettings.instance.isAdmin.value = false;
    events = StreamController<FileEvent>.broadcast();
  });

  tearDown(() => events.close());

  ({
    FakeMusicEngine engine,
    PlayQueueController queue,
    MusicPlayerController player,
  })
  makePlayer(
    WidgetTester tester, {
    Duration duration = const Duration(minutes: 3),
    bool canAutoplay = true,
    bool loadTrack = true,
    List<MusicTrack> tracks = const [_one, _two, _three],
    MusicTrack? startTrack,
  }) {
    final engine = FakeMusicEngine(duration: duration);
    final queue = PlayQueueController(owner: () => 'ann');
    if (loadTrack && tracks.isNotEmpty) {
      queue.playFrom(tracks, startTrack ?? tracks.first);
    }
    final volume = ValueNotifier(1.0);
    final player = MusicPlayerController(
      queue: queue,
      volume: volume,
      setVolumeLevel: (level) async => volume.value = level,
      engine: () => engine,
      canAutoplay: () => canAutoplay,
      mediaUrl: _mediaUrl,
      nowPlayingReporter: _silentReporter,
      playHistoryReporter: _silentHistory,
      loadPosition: (_, {serial}) async => const PlaybackPosition(),
      savePosition: (_, {serial, required position, required duration}) async =>
          const PlaybackPosition(),
    );
    addTearDown(() async {
      await player.stop();
      player.dispose();
    });
    return (engine: engine, queue: queue, player: player);
  }

  MusicController makeLibraryController() {
    final c = MusicController(
      listTracks: ({albumKey, artist, genre}) async => const [_one, _two],
      listAlbums: ({artist}) async => const [
        MusicAlbum(
          key: 'kob',
          title: 'Kind of Blue',
          albumArtist: 'Miles Davis',
          trackCount: 2,
          year: 1959,
        ),
      ],
      listArtists: () async => const [
        MusicArtist(name: 'Miles Davis', albumCount: 1, trackCount: 2),
      ],
      listGenres: () async => const [],
      listHistory: ({sort = MusicHistorySort.recent, limit}) async => const [],
      listPlaylists: () async => const [],
      status: () async => const MusicStatus(trackCount: 2),
      search: (_) async => const [],
      events: events.stream,
    );
    return c;
  }

  Future<void> pumpFrames(WidgetTester tester, [int count = 5]) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pumpAudioPlayer(
    WidgetTester tester,
    MusicPlayerController player, {
    Size size = wideViewport,
    MusicTrack track = _one,
  }) async {
    await pumpApp(
      tester,
      AudioPlayerPage(
        url: _mediaUrl(track.relPath, serial: track.serial),
        name: track.title,
        player: player,
      ),
      size: size,
    );
    await pumpFrames(tester);
  }

  group('AudioPlayerPage keyboard shortcuts (#6087)', () {
    testWidgets('Space toggles play/pause and ignores repeats when held', (
      tester,
    ) async {
      final setup = makePlayer(tester, canAutoplay: true);
      await pumpAudioPlayer(tester, setup.player);

      expect(setup.player.isPlaying, isTrue);
      final initialPauses = setup.engine.pauseCalls;
      final initialPlays = setup.engine.playCalls;

      // Hold Space: key down pauses once; repeats do not re-toggle.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      await pumpFrames(tester);

      expect(setup.engine.pauseCalls, initialPauses + 1);
      expect(setup.engine.playCalls, initialPlays);
      expect(setup.player.isPlaying, isFalse);

      // Press Space again to resume.
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await pumpFrames(tester);
      expect(setup.engine.playCalls, initialPlays + 1);
      expect(setup.player.isPlaying, isTrue);
    });

    testWidgets(
      '← and → seek 10 s for music, clamp at ends, and repeat when held',
      (tester) async {
        final setup = makePlayer(tester, duration: const Duration(seconds: 60));
        await pumpAudioPlayer(tester, setup.player);
        setup.engine.position = const Duration(seconds: 25);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await pumpFrames(tester, 2);
        expect(setup.engine.value.position, const Duration(seconds: 35));

        // Holding → keeps seeking and clamps at the end.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        await pumpFrames(tester, 2);
        expect(setup.engine.value.position, const Duration(seconds: 60));

        // Holding ← keeps seeking back and clamps at zero.
        setup.engine.position = const Duration(seconds: 25);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
        await pumpFrames(tester, 2);
        expect(setup.engine.value.position, Duration.zero);
      },
    );

    testWidgets('← and → seek 15 s back and 30 s forward for long audio', (
      tester,
    ) async {
      final setup = makePlayer(tester, duration: const Duration(minutes: 45));
      await pumpAudioPlayer(tester, setup.player);
      expect(setup.player.isLongAudio, isTrue);

      setup.engine.position = const Duration(minutes: 10);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await pumpFrames(tester, 2);
      expect(
        setup.engine.value.position,
        const Duration(minutes: 10, seconds: 30),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await pumpFrames(tester, 2);
      expect(
        setup.engine.value.position,
        const Duration(minutes: 10, seconds: 15),
      );
    });

    testWidgets(
      'Shift+← and Shift+→ navigate songs and restart track past 3 s',
      (tester) async {
        final setup = makePlayer(tester, tracks: const [_one, _two]);
        await pumpAudioPlayer(tester, setup.player);
        expect(setup.queue.current, _one);

        // Shift+→ moves to next song (holding repeats do not skip twice).
        await _sendShifted(tester, LogicalKeyboardKey.arrowRight, repeats: 2);
        await pumpFrames(tester);
        expect(setup.queue.current, _two);

        // Shift+→ at the end of the queue with repeat off is a silent no-op.
        final loadsBefore = setup.engine.loads.length;
        await _sendShifted(tester, LogicalKeyboardKey.arrowRight);
        await pumpFrames(tester);
        expect(setup.queue.current, _two);
        expect(setup.engine.loads.length, loadsBefore);
        expect(setup.player.error, isNull);

        // Past 3 s, Shift+← restarts the current track first.
        setup.engine.position = const Duration(seconds: 10);
        await _sendShifted(tester, LogicalKeyboardKey.arrowLeft);
        await pumpFrames(tester);
        expect(setup.queue.current, _two);
        expect(setup.engine.value.position, Duration.zero);

        // Near the start (<= 3 s), Shift+← goes back to the previous track.
        await _sendShifted(tester, LogicalKeyboardKey.arrowLeft);
        await pumpFrames(tester);
        expect(setup.queue.current, _one);
      },
    );

    testWidgets('M toggles mute, S toggles shuffle, R cycles repeat', (
      tester,
    ) async {
      final setup = makePlayer(tester);
      await pumpAudioPlayer(tester, setup.player);

      expect(setup.player.muted, isFalse);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyM);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyM);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyM);
      await pumpFrames(tester, 2);
      expect(setup.player.muted, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await pumpFrames(tester, 2);
      expect(setup.player.muted, isFalse);

      expect(setup.queue.shuffle, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await pumpFrames(tester, 2);
      expect(setup.queue.shuffle, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await pumpFrames(tester, 2);
      expect(setup.queue.shuffle, isFalse);

      expect(setup.queue.repeat, MusicRepeatMode.off);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await pumpFrames(tester, 2);
      expect(setup.queue.repeat, MusicRepeatMode.all);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await pumpFrames(tester, 2);
      expect(setup.queue.repeat, MusicRepeatMode.one);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await pumpFrames(tester, 2);
      expect(setup.queue.repeat, MusicRepeatMode.off);
    });

    testWidgets('↑ and ↓ turn the volume up and down 10%', (tester) async {
      final setup = makePlayer(tester);
      await pumpAudioPlayer(tester, setup.player);
      setup.player.setVolume(0.5);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await pumpFrames(tester, 2);
      expect(setup.player.volume, closeTo(0.6, 1e-9));

      // Holding ↓ keeps stepping, down to 0, which reads as muted.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
      for (var i = 0; i < 7; i++) {
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowDown);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
      await pumpFrames(tester, 2);
      expect(setup.player.volume, 0);
      expect(setup.player.muted, isTrue);

      // Shift+↑ is not a shortcut.
      await _sendShifted(tester, LogicalKeyboardKey.arrowUp);
      await pumpFrames(tester, 2);
      expect(setup.player.volume, 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await pumpFrames(tester, 2);
      expect(setup.player.volume, closeTo(0.1, 1e-9));
      expect(setup.player.muted, isFalse);
    });

    testWidgets('the volume slider shows on a computer, not on a phone', (
      tester,
    ) async {
      final slider = find.byKey(const ValueKey('music_volume_slider'));
      final setup = makePlayer(tester);

      await pumpAudioPlayer(tester, setup.player);
      expect(slider, findsNothing, reason: 'an Android tablet');

      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        await pumpAudioPlayer(tester, setup.player);
        expect(slider, findsOneWidget);
        expect(find.byTooltip('Volume (↑ ↓)'), findsOneWidget);

        await pumpAudioPlayer(tester, setup.player, size: narrowViewport);
        expect(slider, findsNothing, reason: 'a narrow window');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('modified browser shortcuts (Ctrl+R, Meta+S, Alt+←) ignore', (
      tester,
    ) async {
      final setup = makePlayer(tester);
      await pumpAudioPlayer(tester, setup.player);
      setup.engine.position = const Duration(seconds: 30);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await pumpFrames(tester, 2);

      expect(setup.queue.repeat, MusicRepeatMode.off);
      expect(setup.queue.shuffle, isFalse);
      expect(setup.engine.value.position, const Duration(seconds: 30));
    });

    testWidgets('? and wide bar button open help dialog; phone hides button', (
      tester,
    ) async {
      final setup = makePlayer(tester);
      await pumpAudioPlayer(tester, setup.player, size: wideViewport);

      final barButton = find.byKey(const ValueKey('audio_player_shortcuts'));
      expect(barButton, findsOneWidget);
      expect(find.byTooltip('Keyboard shortcuts (?)'), findsOneWidget);
      final buttonSize = tester.getSize(barButton);
      expect(buttonSize.width, greaterThanOrEqualTo(48));
      expect(buttonSize.height, greaterThanOrEqualTo(48));

      // Open via bar button.
      await tester.tap(barButton);
      await pumpFrames(tester);
      expect(
        find.byKey(const ValueKey('music_shortcuts_dialog')),
        findsOneWidget,
      );
      expect(find.text('Play or pause'), findsOneWidget);
      expect(find.text('Mute or unmute'), findsOneWidget);
      expect(find.text('Shuffle on or off'), findsOneWidget);
      expect(find.text('Repeat: off, all, one'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('music_shortcuts_close')));
      await pumpFrames(tester);
      expect(
        find.byKey(const ValueKey('music_shortcuts_dialog')),
        findsNothing,
      );

      // Open via ?.
      await _sendQuestion(tester);
      await pumpFrames(tester);
      expect(
        find.byKey(const ValueKey('music_shortcuts_dialog')),
        findsOneWidget,
      );

      // Pressing ? again while open does not stack a second dialog.
      await _sendQuestion(tester);
      await pumpFrames(tester);
      expect(
        find.byKey(const ValueKey('music_shortcuts_dialog')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('music_shortcuts_close')));
      await pumpFrames(tester);

      // On compact phone viewport, the keyboard bar button is hidden (no
      // on-screen clutter), while ? from a hardware keyboard still works.
      await pumpAudioPlayer(tester, setup.player, size: narrowViewport);
      expect(barButton, findsNothing);

      await _sendQuestion(tester);
      await pumpFrames(tester);
      expect(
        find.byKey(const ValueKey('music_shortcuts_dialog')),
        findsOneWidget,
      );
    });

    testWidgets(
      'Space on a focused button activates it once without double-toggling',
      (tester) async {
        final setup = makePlayer(tester, canAutoplay: true);
        await pumpAudioPlayer(tester, setup.player);
        expect(setup.player.isPlaying, isTrue);

        // Focus the Play/Pause button itself and press Space.
        final pauseFinder = find.byTooltip('Pause (Space)');
        final pauseIcon = find.descendant(
          of: pauseFinder,
          matching: find.byType(Icon),
        );
        Focus.of(tester.element(pauseIcon.first)).requestFocus();
        await pumpFrames(tester, 2);

        final pausesBefore = setup.engine.pauseCalls;
        final playsBefore = setup.engine.playCalls;

        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await pumpFrames(tester, 2);

        expect(setup.engine.pauseCalls, pausesBefore + 1);
        expect(setup.engine.playCalls, playsBefore);
        expect(setup.player.isPlaying, isFalse);

        // Focus another button (Queue) and press Space: opens Queue and does
        // NOT resume playback.
        final queueButton = find.byKey(const ValueKey('audio_player_queue'));
        final queueIcon = find.descendant(
          of: queueButton,
          matching: find.byType(Icon),
        );
        Focus.of(tester.element(queueIcon.first)).requestFocus();
        await pumpFrames(tester, 2);

        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await pumpFrames(tester);

        expect(setup.player.isPlaying, isFalse);
        expect(find.text('Queue'), findsOneWidget);
      },
    );

    testWidgets('shortcuts do not fire while More options menu is open', (
      tester,
    ) async {
      final setup = makePlayer(tester, canAutoplay: true);
      await pumpAudioPlayer(tester, setup.player);

      await tester.tap(find.byKey(const ValueKey('audio_player_more')));
      await pumpFrames(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await pumpFrames(tester, 2);

      expect(setup.player.muted, isFalse);
      expect(setup.queue.shuffle, isFalse);
      expect(setup.queue.repeat, MusicRepeatMode.off);
    });

    testWidgets('player button tooltips name their shortcuts', (tester) async {
      final setup = makePlayer(tester, canAutoplay: true);
      await pumpAudioPlayer(tester, setup.player, size: wideViewport);

      for (final tip in const [
        'Back 10 seconds (←)',
        'Pause (Space)',
        'Forward 10 seconds (→)',
        'Mute (M)',
        'Shuffle off (S)',
        'Previous (Shift+←)',
        'Next (Shift+→)',
        'Repeat off (R)',
        'Keyboard shortcuts (?)',
      ]) {
        expect(find.byTooltip(tip), findsOneWidget, reason: tip);
      }
    });
  });

  group('Music pages, typing rules, and isolation (#6087)', () {
    testWidgets(
      'MusicPage answers shortcuts when loaded, ignores them while typing in search or dialogs, and resumes after leaving focus',
      (tester) async {
        final setup = makePlayer(tester, canAutoplay: true);
        // Load a track into the engine so play/pause and seek act on it.
        setup.player.togglePlay();
        await pumpFrames(tester);
        expect(setup.player.isPlaying, isTrue);

        final library = makeLibraryController();
        addTearDown(library.dispose);

        await pumpApp(
          tester,
          MusicPage(controller: library, player: setup.player),
          size: wideViewport,
        );
        await pumpFrames(tester);

        // Shortcut works directly on MusicPage.
        await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
        await pumpFrames(tester, 2);
        expect(setup.player.muted, isTrue);

        // Focus the Music search field and type shortcut keys.
        final searchField = find.byKey(const ValueKey('music_search'));
        await tester.tap(searchField);
        await pumpFrames(tester, 2);

        final mutedBefore = setup.player.muted;
        final playingBefore = setup.player.isPlaying;
        final shuffleBefore = setup.queue.shuffle;
        final repeatBefore = setup.queue.repeat;

        await tester.sendKeyEvent(LogicalKeyboardKey.keyM, character: 'm');
        await tester.sendKeyEvent(LogicalKeyboardKey.keyS, character: 's');
        await tester.sendKeyEvent(LogicalKeyboardKey.keyR, character: 'r');
        await tester.sendKeyEvent(LogicalKeyboardKey.space, character: ' ');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await _sendQuestion(tester);
        await pumpFrames(tester, 2);

        expect(setup.player.volume, 1);
        expect(setup.player.muted, mutedBefore);
        expect(setup.player.isPlaying, playingBefore);
        expect(setup.queue.shuffle, shuffleBefore);
        expect(setup.queue.repeat, repeatBefore);
        expect(
          find.byKey(const ValueKey('music_shortcuts_dialog')),
          findsNothing,
        );

        // Unfocus the search field; shortcuts work again!
        FocusManager.instance.primaryFocus?.unfocus();
        await pumpFrames(tester, 2);

        await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
        await pumpFrames(tester, 2);
        expect(setup.queue.shuffle, isTrue);

        // Open a dialog (e.g. tag editor / alert dialog): shortcuts must not
        // fire while any dialog is open.
        final ctx = tester.element(find.byType(MusicPage));
        unawaited(
          showDialog<void>(
            context: ctx,
            builder: (_) => const AlertDialog(
              title: Text('Edit info'),
              content: TextField(),
            ),
          ),
        );
        await pumpFrames(tester);

        await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await pumpFrames(tester, 2);
        expect(setup.queue.repeat, MusicRepeatMode.off);
        expect(setup.player.isPlaying, isTrue);
      },
    );

    testWidgets('shortcuts do nothing when no song is loaded', (tester) async {
      final setup = makePlayer(tester, loadTrack: false);
      expect(setup.player.track, isNull);

      final library = makeLibraryController();
      addTearDown(library.dispose);

      await pumpApp(
        tester,
        MusicPage(controller: library, player: setup.player),
        size: wideViewport,
      );
      await pumpFrames(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await _sendShifted(tester, LogicalKeyboardKey.arrowLeft);
      await _sendShifted(tester, LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await pumpFrames(tester, 2);

      expect(setup.player.isPlaying, isFalse);
      expect(setup.player.muted, isFalse);
      expect(setup.queue.shuffle, isFalse);
      expect(setup.queue.repeat, MusicRepeatMode.off);
      expect(setup.engine.loads, isEmpty);
      expect(setup.player.error, isNull);
    });

    testWidgets('shortcuts are inactive outside Music pages', (tester) async {
      final setup = makePlayer(tester, canAutoplay: true);
      setup.player.togglePlay();
      await pumpFrames(tester);
      expect(setup.player.isPlaying, isTrue);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: Center(child: Text('Other page'))),
        ),
      );
      await pumpFrames(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await _sendQuestion(tester);
      await pumpFrames(tester, 2);

      expect(setup.player.isPlaying, isTrue);
      expect(setup.player.muted, isFalse);
      expect(setup.queue.shuffle, isFalse);
      expect(setup.queue.repeat, MusicRepeatMode.off);
      expect(
        find.byKey(const ValueKey('music_shortcuts_dialog')),
        findsNothing,
      );
    });

    testWidgets(
      'shortcuts work on album, artist, playlist, smart playlist, composer, and work pages',
      (tester) async {
        Future<void> verifyPage(
          Widget page,
          MusicPlayerController player,
        ) async {
          final mutedBefore = player.muted;
          await pumpApp(tester, page, size: wideViewport);
          await pumpFrames(tester);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
          await pumpFrames(tester, 2);
          expect(player.muted, !mutedBefore, reason: '${page.runtimeType}');
        }

        final setup = makePlayer(tester, canAutoplay: true);

        final albumController = makeLibraryController();
        addTearDown(albumController.dispose);
        await verifyPage(
          MusicAlbumPage(
            albumKey: 'kob',
            controller: albumController,
            player: setup.player,
          ),
          setup.player,
        );

        final artistController = makeLibraryController();
        final personController = ClassicalPersonController(
          name: 'Miles Davis',
          getPerson: (_) async => const MusicPersonDetail(name: 'Miles Davis'),
        );
        addTearDown(artistController.dispose);
        addTearDown(personController.dispose);
        await verifyPage(
          MusicArtistPage(
            name: 'Miles Davis',
            controller: artistController,
            personController: personController,
            player: setup.player,
          ),
          setup.player,
        );

        final playlistController = MusicPlaylistController(
          name: 'Road Trip',
          getPlaylist: (_) async => const MusicPlaylist(name: 'Road Trip'),
        );
        addTearDown(playlistController.dispose);
        await verifyPage(
          MusicPlaylistPage(
            name: 'Road Trip',
            controller: playlistController,
            player: setup.player,
          ),
          setup.player,
        );

        final smartController = SmartPlaylistController(
          name: 'Jazz',
          getSmartPlaylist: (_, {offset = 0, limit = 50, seed}) async =>
              const SmartPlaylistDetail(
                name: 'Jazz',
                spec: SmartPlaylistSpec(),
                ruleSummary: 'All songs',
                total: 0,
              ),
        );
        addTearDown(smartController.dispose);
        await verifyPage(
          SmartPlaylistPage(
            name: 'Jazz',
            controller: smartController,
            player: setup.player,
          ),
          setup.player,
        );

        final composerController = ClassicalComposerController(
          composer: 'Beethoven',
          listWorks: ({composer}) async => const [],
          listTracks: ({composer}) async => const [],
        );
        addTearDown(composerController.dispose);
        await verifyPage(
          ClassicalComposerPage(
            name: 'Beethoven',
            controller: composerController,
            player: setup.player,
          ),
          setup.player,
        );

        final workController = ClassicalWorkController(
          workKey: 'sym5',
          getWork: (_) async => const MusicWorkDetail(
            workKey: 'sym5',
            title: 'Symphony No. 5',
            composer: 'Beethoven',
          ),
        );
        addTearDown(workController.dispose);
        await verifyPage(
          ClassicalWorkPage(
            workKey: 'sym5',
            controller: workController,
            player: setup.player,
          ),
          setup.player,
        );
      },
    );
  });
}
