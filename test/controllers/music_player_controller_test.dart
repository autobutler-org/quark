// cspell:ignore unmuting unleveled

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_gain.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/media_session.dart';
import 'package:quark/services/now_playing_reporter.dart';
import 'package:quark/services/play_history_reporter.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../support/fake_video_player_platform.dart';

/// #4764: the app's one player outlives the page that started it, and
/// belongs to one sign-in.
void main() {
  const one = MusicTrack(relPath: 'Music/one.mp3', title: 'One');
  const two = MusicTrack(relPath: 'Music/two.mp3', title: 'Two');
  late FakeVideoPlayerPlatform platform;
  late String owner;
  late PlayQueueController queue;
  late MusicPlayerController player;
  late int cleared;
  late bool canAutoplay;
  late FakeMediaSession session;

  Uri media(String relPath, {String? serial}) => Uri.http(
    'quark.test',
    '/api/v0/files/download',
    {'filePath': relPath, 'serial': ?serial},
  );

  MusicPlayerController makePlayer({
    Future<MusicGain?> Function(MusicTrack track)? gainOf,
    ValueListenable<ReplayGainMode>? replayGainMode,
  }) => MusicPlayerController(
    queue: queue,
    gainOf: gainOf,
    replayGainMode: replayGainMode,
    canAutoplay: () => canAutoplay,
    mediaUrl: media,
    mediaSession: session,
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
    platform = FakeVideoPlayerPlatform();
    VideoPlayerPlatform.instance = platform;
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

    expect(platform.created, 1);
    expect(platform.playCalls, 1);
    expect(player.player, isNotNull);

    await player.stop();
    await tester.pump();
  });

  testWidgets('a track that ends moves on to the next', (tester) async {
    queue.playFrom([one, two], one);
    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);

    platform.complete();
    await settle(tester);

    expect(player.track, two);
    expect(platform.created, 2);

    await player.stop();
    await tester.pump();
  });

  testWidgets('opening the file already playing plays on', (tester) async {
    queue.playFrom([one, two], one);
    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);

    player.open(media(one.relPath), 'one.mp3');
    await settle(tester);

    expect(platform.created, 1);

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

    expect(session.track, one);
    expect(session.playing, isTrue);

    await player.stop();
    await tester.pump();

    expect(session.track, isNull);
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
    expect(platform.playCalls, 1);
    expect(player.isPlaying, isTrue);

    final pauses = platform.pauseCalls;
    actions.pause();
    await settle(tester);
    expect(platform.pauseCalls, pauses + 1);
    expect(player.isPlaying, isFalse);

    actions.seekTo(const Duration(seconds: 5));
    await settle(tester);
    expect(platform.seeks.last, const Duration(seconds: 5));

    // The next track starts at its beginning, where previous goes back a
    // track rather than to the start of this one.
    platform.position = Duration.zero;
    actions.next();
    await settle(tester);
    expect(player.track, two);
    expect(session.track, two);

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
    final pauses = platform.pauseCalls;

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await settle(tester);

    expect(platform.pauseCalls, pauses);
    expect(player.isPlaying, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    await player.stop();
    await tester.pump();
  });

  group('volume leveling (#4765)', () {
    const gains = {
      'Music/one.mp3': MusicGain(trackGainDb: -20, albumGainDb: -6),
      'Music/two.mp3': MusicGain(trackGainDb: 6),
    };
    late ValueNotifier<ReplayGainMode> mode;
    late List<String> reads;

    setUp(() {
      player.dispose();
      mode = ValueNotifier(ReplayGainMode.track);
      reads = [];
      player = makePlayer(
        replayGainMode: mode,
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

      expect(platform.volumes.last, closeTo(0.1, 1e-9));
      expect(platform.playCalls, 1);

      player.next();
      await settle(tester);
      expect(
        platform.volumes.last,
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
      expect(platform.volumes.last, closeTo(0.5012, 1e-4));

      mode.value = ReplayGainMode.off;
      await settle(tester);
      expect(platform.volumes.last, 1);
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
      expect(platform.volumes.last, 0);

      player.toggleMute();
      await settle(tester);
      expect(platform.volumes.last, closeTo(0.1, 1e-9));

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
      expect(platform.volumes.where((v) => v != 1), isEmpty);

      await player.stop();
      await tester.pump();
    });
  });
}

/// Records what the player tells the system's now-playing session.
class FakeMediaSession implements MediaSession {
  MediaSessionActions? actions;
  MusicTrack? track;
  bool playing = false;
  bool cleared = false;

  @override
  void bind(MediaSessionActions actions) => this.actions = actions;

  @override
  void update({
    required MusicTrack track,
    required bool playing,
    required Duration position,
    required Duration duration,
  }) {
    this.track = track;
    this.playing = playing;
    cleared = false;
  }

  @override
  void clear() {
    track = null;
    playing = false;
    cleared = true;
  }
}
