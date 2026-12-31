import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/pages/video_viewer_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/chat_attachment_playback.dart';
import 'package:quark/widgets/chat/chat_local_video_page.dart';
import 'package:quark/widgets/layout/music_player_bar_host.dart';
import 'package:quark/widgets/layout/small_video_host.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../../support/fake_chat_rooms.dart';
import '../../support/fake_media_session.dart';
import '../../support/fake_music_engine.dart';
import '../../support/fake_video_player_platform.dart';
import '../../support/pump.dart';

/// #5840: a video goes on in a small window over every page, from Files and
/// from Chat, with the one player it started with.
void main() {
  final owner = VideoWindowController.instance;
  final window = find.byKey(const ValueKey('floating_window'));
  final shrink = find.byKey(const ValueKey('video_small_window_button'));
  Finder key(String name) => find.byKey(ValueKey('floating_window_$name'));

  late VideoPlayerPlatform original;
  late FakeVideoPlayerPlatform platform;
  late MusicPlayerController music;
  late PlayQueueController queue;
  late List<Duration> saved;
  late GoRouter router;
  late FakeChatRooms rooms;
  late List<int> opened;

  setUp(() {
    original = VideoPlayerPlatform.instance;
    platform = VideoPlayerPlatform.instance = FakeVideoPlayerPlatform(
      duration: const Duration(minutes: 1),
    );
    queue = PlayQueueController(owner: () => 'ann');
    music = MusicPlayerController(
      queue: queue,
      engine: FakeMusicEngine.new,
      mediaSession: FakeMediaSession(),
    );
    saved = [];
    opened = [];
    rooms = FakeChatRooms();
  });
  tearDown(() {
    if (owner.windowed case final video?) unawaited(owner.close(video));
    music.dispose();
    VideoPlayerPlatform.instance = original;
  });

  /// A playing video never settles.
  Future<void> run(WidgetTester tester) async {
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Widget viewer(String path, {VoidCallback? onClose}) => VideoViewerPage(
    url: Uri.http('quark.test', '$apiBasePath/files/download', {
      'filePath': path,
    }),
    name: path.split('/').last,
    canAutoplay: () => true,
    onClose: onClose,
    loadPlayback: (_, {serial}) async =>
        const PlaybackPosition(position: Duration(seconds: 5)),
    savePlayback: (_, {serial, required position, required duration}) async {
      saved.add(position);
      return PlaybackPosition(position: position);
    },
  );

  Future<void> pumpAppShell(
    WidgetTester tester, {
    Size size = narrowViewport,
  }) async {
    setViewport(tester, size);
    GoRoute page(String path) => GoRoute(
      path: path,
      builder: (_, _) => Scaffold(
        appBar: AppBar(title: Text('at $path')),
        body: Align(
          alignment: Alignment.bottomLeft,
          child: TextButton(onPressed: () {}, child: const Text('page')),
        ),
      ),
    );
    router = GoRouter(
      initialLocation: '/files',
      routes: [
        page('/files'),
        page('/photos'),
        page('/chat'),
        GoRoute(
          path: '${AppRoutes.viewFile}/:path(.*)',
          builder: (context, state) => viewer(
            state.pathParameters['path']!,
            onClose: () => context.pop(),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        routerConfig: router,
        builder: (context, child) => MusicPlayerBarHost(
          player: music,
          onOpen: (_) {},
          voice: ChatVoicePlayerController.instance,
          onOpenVoice: (_) {},
          rooms: ChatRoomController.instance,
          onOpenRoom: (_) {},
          onChooseMicrophone: () {},
          video: owner,
          child: SmallVideoHost(
            video: owner,
            rooms: rooms,
            onOpenRoom: opened.add,
            child: child!,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await run(tester);
  }

  Future<void> openFile(WidgetTester tester, String path) async {
    unawaited(router.push(AppRoutes.viewFilePath(path)));
    await run(tester);
  }

  /// Lets a player's own teardown, and the deletion of a file, finish: they
  /// go in and out of the fake clock.
  Future<void> letGo(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  /// Waits for real file work, which a busy machine can make slow, until
  /// [done]. Gives up after 10 seconds, and the test's own checks then fail.
  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  VideoPlayerController player(WidgetTester tester) =>
      tester.widget<VideoPlayer>(find.byType(VideoPlayer)).controller;

  testBothViewports('a Files video plays on from its page to the window, '
      'over other pages, and back', (tester, size) async {
    await pumpAppShell(tester, size: size);
    await openFile(tester, 'Movies/a.mp4');
    final playing = player(tester);
    expect(playing.value.isPlaying, isTrue);
    final picture = tester.state(find.byType(VideoPlayer));

    await tap(tester, shrink);
    expect(find.byType(VideoViewerPage), findsNothing);
    expect(find.text('at /files'), findsOneWidget);
    expect(window, findsOneWidget);
    expect(
      find.descendant(of: window, matching: find.byType(VideoPlayer)),
      findsOneWidget,
    );
    for (final path in ['/photos', '/chat', '/files']) {
      router.go(path);
      await run(tester);
      expect(player(tester), same(playing));
      expect(playing.value.isPlaying, isTrue);
    }

    router.go('/photos');
    await run(tester);
    await tap(tester, key('expand'));
    expect(window, findsNothing);
    expect(find.byType(VideoViewerPage), findsOneWidget);
    expect(player(tester), same(playing));
    // One element throughout: a browser stops a video that leaves the page.
    expect(tester.state(find.byType(VideoPlayer)), same(picture));
    expect(playing.value.isPlaying, isTrue);
    expect(platform.created, 1);
    expect(platform.disposed, isEmpty);
    expect(platform.seeks, [const Duration(seconds: 5)]);

    // Closed from its page, it goes back to where it was expanded from.
    router.pop();
    await run(tester);
    await letGo(tester);
    expect(find.text('at /photos'), findsOneWidget);
    expect(platform.disposed, [1]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the place is saved from the window', (tester) async {
    await pumpAppShell(tester);
    await openFile(tester, 'a.mp4');
    await tap(tester, shrink);
    platform.position = const Duration(seconds: 30);
    await run(tester);
    await tap(tester, key('play'));
    expect(saved.last, const Duration(seconds: 30));

    await tap(tester, key('play'));
    platform.position = const Duration(seconds: 42);
    await run(tester);
    await tap(tester, key('close'));
    await letGo(tester);
    expect(window, findsNothing);
    expect(saved.last, const Duration(seconds: 42));
    expect(platform.disposed, [1]);
  });

  /// Has the room show the camera of [id], or none.
  void film(int? id, {bool isShowing = true}) => rooms.change(
    () => rooms
      ..phase = ChatRoomPhase.inside
      ..channelId = 7
      ..title = '#family'
      ..windowPicture = id == null
          ? null
          : ChatRoomPictureItem(
              person: ChatRoomPersonItem(id: '$id', name: 'Person $id'),
              isShowing: isShowing,
            ),
  );

  testBothViewports('a voice room has a window of its own (#5845)', (
    tester,
    size,
  ) async {
    await pumpAppShell(tester, size: size);
    film(2, isShowing: false);
    await run(tester);
    expect(window, findsOneWidget);
    expect(find.byKey(const ValueKey('video_2')), findsOneWidget);
    expect(find.byKey(const ValueKey('room_picture_avatar_2')), findsOneWidget);
    expect(key('play'), findsNothing);

    film(3);
    await run(tester);
    expect(find.byKey(const ValueKey('video_3')), findsOneWidget);
    expect(find.byKey(const ValueKey('video_2')), findsNothing);
    await tap(tester, key('expand'));
    expect(opened, [7]);
    await tap(tester, key('close'));
    expect(rooms.calls, ['close window']);
    film(null);
    await run(tester);
    expect(window, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a voice room takes the window from a paused video only', (
    tester,
  ) async {
    await pumpAppShell(tester);
    await openFile(tester, 'a.mp4');
    await tap(tester, shrink);
    film(2);
    await run(tester);
    expect(find.byType(VideoPlayer), findsOneWidget, reason: 'it plays');
    expect(window, findsOneWidget);

    // As joining does.
    owner.pause();
    await run(tester);
    expect(window, findsOneWidget);
    expect(find.byType(VideoPlayer), findsNothing);
    expect(find.byKey(const ValueKey('video_2')), findsOneWidget);

    film(null);
    await run(tester);
    expect(find.byType(VideoPlayer), findsOneWidget);
    expect(window, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('opening another video replaces it', (tester) async {
    await pumpAppShell(tester);
    await openFile(tester, 'a.mp4');
    await tap(tester, shrink);
    await openFile(tester, 'b.mp4');
    await letGo(tester);
    expect(window, findsNothing);
    expect(platform.created, 2);
    expect(platform.disposed, [1]);
    expect(tester.takeException(), isNull);
    router.pop();
    await run(tester);
  });

  testWidgets('a browser that stops the moved video is told to go on', (
    tester,
  ) async {
    await pumpAppShell(tester);
    await openFile(tester, 'a.mp4');
    await tester.ensureVisible(shrink);
    await tester.tap(shrink);
    await tester.pump();
    platform.pausedByBrowser();
    await run(tester);
    expect(player(tester).value.isPlaying, isTrue);
    expect(platform.playCalls, greaterThan(1));
    await tap(tester, key('close'));
  });

  testBothViewports('keeps clear of the music bar, and Tab reaches it', (
    tester,
    size,
  ) async {
    const track = MusicTrack(relPath: 'one.mp3', title: 'One');
    queue.playFrom([track], track);
    await pumpAppShell(tester, size: size);
    await openFile(tester, 'a.mp4');
    await tap(tester, shrink);
    final bar = find.byKey(const ValueKey('music_player_bar'));
    expect(bar, findsOneWidget);
    for (var i = 0; i < 4; i++) {
      await tap(tester, key('move'));
      expect(tester.getRect(window).overlaps(tester.getRect(bar)), isFalse);
      expect(tester.getSize(key('close')), const Size(48, 48));
    }
    // With the bar gone, only the window gives Tab a way out of the page.
    await music.close();
    await run(tester);
    expect(bar, findsNothing);
    bool onClose() {
      final focused = FocusManager.instance.primaryFocus?.context;
      return focused != null &&
          find
              .descendant(
                of: key('close'),
                matching: find.byElementPredicate((e) => e == focused),
              )
              .evaluate()
              .isNotEmpty;
    }

    for (var i = 0; i < 12 && !onClose(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(onClose(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await run(tester);
    expect(window, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the page under the window keeps its touches and its state', (
    tester,
  ) async {
    await pumpAppShell(tester);
    await openFile(tester, 'a.mp4');
    final page = tester.element(find.text('at /files', skipOffstage: false));
    await tap(tester, shrink);
    expect(tester.element(find.text('at /files')), same(page));
    final hit = tester.hitTestOnBinding(const Offset(20, 600));
    final body = tester.renderObject(find.byType(Scaffold));
    expect(hit.path.any((entry) => entry.target == body), isTrue);
    await tap(tester, key('close'));
  });

  group('from Chat', () {
    late Directory temporary;

    /// Decrypting writes a real file, outside the fake clock.
    Future<void> play(WidgetTester tester, String id) async {
      final context = tester.element(find.byType(Scaffold).first);
      await tester.runAsync(() async {
        unawaited(
          playChatAttachmentVideo(
            context: context,
            id: id,
            name: '$id.mp4',
            plaintext: Stream.value([1, 2, 3]),
          ),
        );
      });
      final page = find.byType(ChatLocalVideoPage);
      await waitFor(tester, () => page.evaluate().isNotEmpty);
      await run(tester);
      temporary = File.fromUri(Uri.parse(player(tester).dataSource)).parent;
      expect(temporary.existsSync(), isTrue);
    }

    testWidgets('it plays on, and closing deletes its file', (tester) async {
      await pumpAppShell(tester);
      router.go('/chat');
      await run(tester);
      await play(tester, 'clip');
      final playing = player(tester);

      await tap(tester, shrink);
      expect(find.byType(ChatLocalVideoPage), findsNothing);
      router.go('/photos');
      await run(tester);
      expect(player(tester), same(playing));
      expect(playing.value.isPlaying, isTrue);
      expect(temporary.existsSync(), isTrue);

      await tap(tester, key('expand'));
      expect(window, findsNothing);
      expect(find.byType(ChatLocalVideoPage), findsOneWidget);
      expect(player(tester), same(playing));
      expect(playing.value.isPlaying, isTrue);

      await tap(tester, shrink);
      // The same video opened again is the one in the window.
      await play(tester, 'clip');
      expect(player(tester), same(playing));
      await tap(tester, shrink);
      await tap(tester, key('close'));
      await letGo(tester);
      await waitFor(tester, () => !temporary.existsSync());
      expect(window, findsNothing);
      expect(platform.created, 1);
      expect(platform.disposed, [1]);
      expect(temporary.existsSync(), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('closing its page deletes its file', (tester) async {
      await pumpAppShell(tester);
      await play(tester, 'clip');
      router.pop();
      await run(tester);
      await letGo(tester);
      await waitFor(tester, () => !temporary.existsSync());
      expect(platform.disposed, [1]);
      expect(temporary.existsSync(), isFalse);
    });
  });
}
