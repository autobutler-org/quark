import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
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
    FakeVideoPlayerPlatform platform,
  ) async {
    VideoPlayerPlatform.instance = platform;
    setViewport(tester, const Size(412, 915));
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
          name: 'clip.mp4',
          open: () => VideoPlayerController.networkUrl(
            Uri.parse('http://quark.test/clip.mp4'),
          ),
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
}
