import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/video_session.dart';
import 'package:quark/widgets/chat/chat_local_video_page.dart';
import 'package:quark_widgets/quark_widgets.dart' show QuarkLoader;
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../../support/fake_video_player_platform.dart';
import '../../support/pump.dart';

/// #5745: a video opened from a chat message closes with a swipe down, as one
/// opened from Files does.
void main() {
  late VideoPlayerPlatform original;

  setUp(() => original = VideoPlayerPlatform.instance);
  tearDown(() => VideoPlayerPlatform.instance = original);

  /// Waits for the player's own teardown, which ends outside the fake clock.
  Future<void> letPlayerGo(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }

  Future<void> open(
    WidgetTester tester,
    FakeVideoPlayerPlatform platform, {
    Size size = const Size(412, 915),
    VoidCallback? onSaveToDevice,
    VoidCallback? onSaveToFiles,
  }) async {
    VideoPlayerPlatform.instance = platform;
    setViewport(tester, size);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(body: Text('chat')),
      ),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => ChatLocalVideoPage(
          session: VideoSession(
            id: 'clip',
            name: 'clip.mp4',
            player: VideoPlayerController.networkUrl(
              Uri.parse('http://quark.test/clip.mp4'),
            ),
          ),
          onSaveToDevice: onSaveToDevice,
          onSaveToFiles: onSaveToFiles,
        ),
      ),
    );
    // Bounded pumps: neither a loader nor a playing video settles.
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> swipe(WidgetTester tester, Finder from, double dy) async {
    await tester.timedDrag(
      from,
      Offset(0, dy),
      const Duration(milliseconds: 300),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await letPlayerGo(tester);
  }

  final page = find.byType(ChatLocalVideoPage);

  testWidgets('a swipe down closes the video; a short one does not', (
    tester,
  ) async {
    final platform = FakeVideoPlayerPlatform(
      duration: const Duration(minutes: 1),
    );
    await open(tester, platform);
    final video = find.byType(VideoPlayer);
    expect(video, findsOneWidget);

    await swipe(tester, video, 30);
    expect(page, findsOneWidget);

    await swipe(tester, video, 300);
    expect(page, findsNothing);
    expect(find.text('chat'), findsOneWidget);
    expect(platform.disposed, [1]);
  });

  testWidgets('a swipe down closes a video that cannot be played', (
    tester,
  ) async {
    await open(tester, FakeVideoPlayerPlatform(failInit: true));
    await letPlayerGo(tester);
    expect(find.byType(QuarkLoader), findsNothing);

    await swipe(tester, page, 300);
    expect(page, findsNothing);
  });

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('the bar saves the video at ${size.width}', (tester) async {
      final saved = <String>[];
      await open(
        tester,
        FakeVideoPlayerPlatform(duration: const Duration(minutes: 1)),
        size: size,
        onSaveToDevice: () => saved.add('device'),
        onSaveToFiles: () => saved.add('files'),
      );

      await tester.tap(find.byTooltip('Save to device'));
      await tester.tap(find.byTooltip('Save to my files'));

      expect(saved, ['device', 'files']);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await letPlayerGo(tester);
    });
  }
}
