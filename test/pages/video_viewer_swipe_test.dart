import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/video_viewer_page.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/video_viewer/fullscreen_video_page.dart';
import 'package:quark_widgets/quark_widgets.dart' show EmptyStateWidget;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../support/fake_video_player_platform.dart';
import '../support/pump.dart';

/// #5729: swiping down on a video did nothing, where the photo beside it
/// followed the finger and closed.
void main() {
  const phone = Size(412, 915);
  final url = Uri.parse('http://quark.test/clip.mp4');
  late FakeVideoPlayerPlatform platform;
  late VideoPlayerPlatform original;
  late int closes;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    original = VideoPlayerPlatform.instance;
    platform = FakeVideoPlayerPlatform(duration: const Duration(minutes: 1));
    VideoPlayerPlatform.instance = platform;
    closes = 0;
  });
  tearDown(() => VideoPlayerPlatform.instance = original);

  /// Lets the player load; a loader on screen never settles.
  Future<void> load(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Pushes [page] over a host page.
  Future<void> push(
    WidgetTester tester,
    Widget page, {
    Size size = phone,
    bool disableAnimations = false,
  }) async {
    final navigator = GlobalKey<NavigatorState>();
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: disableAnimations),
          child: child!,
        ),
        home: const Scaffold(body: Text('host')),
      ),
    );
    navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => page));
    await load(tester);
  }

  /// Pushes the video viewer. With [stays], asking it to close only counts.
  Future<void> pushVideo(
    WidgetTester tester, {
    Size size = phone,
    bool stays = false,
    bool disableAnimations = false,
  }) => push(
    tester,
    VideoViewerPage(
      url: url,
      name: 'clip.mp4',
      canAutoplay: () => false,
      onClose: stays ? () => closes++ : null,
    ),
    size: size,
    disableAnimations: disableAnimations,
  );

  final viewer = find.byType(VideoViewerPage);
  final fullscreen = find.byType(FullscreenVideoPage);
  final picture = find.byType(VideoPlayer);

  /// Waits for the player's own teardown, which ends outside the fake clock.
  Future<void> expectPlayerGone(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    expect(platform.disposed, [1]);
  }

  Rect rect(WidgetTester tester) => tester.getRect(picture);

  double opacityOver(WidgetTester tester, Finder of) => tester
      .widgetList<Opacity>(
        find.ancestor(of: of, matching: find.byType(Opacity)),
      )
      .fold(1, (opacity, widget) => opacity * widget.opacity);

  Future<TestGesture> drag(
    WidgetTester tester,
    Offset delta, {
    Offset? from,
    PointerDeviceKind kind = PointerDeviceKind.touch,
  }) async {
    final gesture = await tester.startGesture(
      from ?? tester.getCenter(picture),
      kind: kind,
    );
    final steps = (delta.distance / 10).ceil();
    for (var i = 0; i < steps; i++) {
      await gesture.moveBy(delta / steps.toDouble());
      await tester.pump(const Duration(milliseconds: 16));
    }
    return gesture;
  }

  Future<void> swipe(WidgetTester tester, Offset delta, {Offset? from}) async {
    await (await drag(tester, delta, from: from)).up();
    await tester.pumpAndSettle();
  }

  testWidgets('the video follows, shrinks, and everything over it fades', (
    tester,
  ) async {
    await pushVideo(tester);
    final before = rect(tester);
    final gesture = await drag(tester, const Offset(40, 160));

    final during = rect(tester);
    expect(during.center.dy, greaterThan(before.center.dy + 100));
    expect(during.width, lessThan(before.width));
    for (final bar in [
      find.byType(ChromeAppBar),
      find.byType(VideoProgressIndicator),
    ]) {
      expect(opacityOver(tester, bar), inExclusiveRange(0.2, 0.8));
    }
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(rect(tester), before);
    expect(viewer, findsOneWidget);
  });

  for (final size in const [phone, Size(1024, 768)]) {
    testWidgets('it closes and lets go of the player at ${size.width}', (
      tester,
    ) async {
      await pushVideo(tester, size: size);
      expect(platform.disposed, isEmpty);
      await swipe(tester, const Offset(0, 200));
      expect(viewer, findsNothing);
      expect(find.text('host'), findsOneWidget);
      await expectPlayerGone(tester);
    });
  }

  testWidgets('it closes through onClose, once, and comes back if refused', (
    tester,
  ) async {
    await pushVideo(tester, stays: true);
    final before = rect(tester);
    await swipe(tester, const Offset(0, 200));
    expect(closes, 1);
    expect(rect(tester), before);
    expect(opacityOver(tester, find.byType(ChromeAppBar)), 1);
  });

  testWidgets('let go early, it springs home', (tester) async {
    await pushVideo(tester);
    final before = rect(tester);
    final gesture = await drag(
      tester,
      const Offset(0, ImageViewerConfig.dismissDragDistance - 20),
    );
    final held = rect(tester).center.dy;
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    expect(
      rect(tester).center.dy,
      inExclusiveRange(before.center.dy + 1, held),
    );
    await tester.pumpAndSettle();
    expect(rect(tester), before);
    expect(viewer, findsOneWidget);
  });

  group('a drag down from the controls moves nothing:', () {
    final controls = {
      'the seek bar': find.byType(VideoProgressIndicator),
      'the sound button': find.byTooltip('Mute'),
      'the play button': find.byTooltip('Play (Space)'),
    };
    for (final MapEntry(key: name, value: control) in controls.entries) {
      testWidgets(name, (tester) async {
        // Short of the window, so there is room below the controls to drag.
        await push(
          tester,
          Padding(
            padding: const EdgeInsets.only(bottom: 300),
            child: VideoViewerPage(
              url: url,
              name: 'clip.mp4',
              canAutoplay: () => false,
            ),
          ),
        );
        final before = rect(tester);
        final gesture = await drag(
          tester,
          const Offset(0, 250),
          from: tester.getCenter(control),
        );
        expect(rect(tester), before);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(viewer, findsOneWidget);
      });
    }

    testWidgets('scrubbing sideways and down still seeks', (tester) async {
      await pushVideo(tester);
      final bar = find.byType(VideoProgressIndicator);
      await swipe(tester, const Offset(120, 60), from: tester.getCenter(bar));
      expect(platform.seeks, isNotEmpty);
      expect(viewer, findsOneWidget);
    });
  });

  testWidgets('a mouse drag moves nothing', (tester) async {
    await pushVideo(tester, size: wideViewport);
    final before = rect(tester);
    final gesture = await drag(
      tester,
      const Offset(0, 250),
      kind: PointerDeviceKind.mouse,
    );
    expect(rect(tester), before);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(viewer, findsOneWidget);
  });

  testWidgets('a tap still hides and shows the controls', (tester) async {
    await pushVideo(tester);
    final play = find.byTooltip('Play (Space)');
    expect(play.hitTestable(), findsOneWidget);
    await tester.tapAt(tester.getCenter(picture));
    await tester.pumpAndSettle();
    expect(play.hitTestable(), findsNothing);
    await tester.tapAt(tester.getCenter(picture));
    await tester.pumpAndSettle();
    expect(play.hitTestable(), findsOneWidget);
  });

  testWidgets('it stays put while trimming', (tester) async {
    await pushVideo(tester);
    await tester.tap(find.byKey(const ValueKey('video_viewer_more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('video_viewer_trim')));
    await tester.pumpAndSettle();
    await swipe(tester, const Offset(0, 250));
    expect(find.text('Save Clip'), findsOneWidget);
  });

  testWidgets('it stays put in the split view', (tester) async {
    await push(
      tester,
      Scaffold(
        body: EmbeddedFilePaneScope(
          isSidebarCollapsed: false,
          onToggleSidebar: () {},
          child: VideoViewerPage(
            url: url,
            name: 'clip.mp4',
            canAutoplay: () => false,
          ),
        ),
      ),
      size: const Size(1024, 768),
    );
    await swipe(tester, const Offset(0, 250));
    expect(viewer, findsOneWidget);
  });

  testWidgets('a video that will not play closes too', (tester) async {
    VideoPlayerPlatform.instance = FakeVideoPlayerPlatform(failInit: true);
    await pushVideo(tester);
    expect(find.byType(EmptyStateWidget), findsOneWidget);
    await swipe(tester, const Offset(0, 200), from: const Offset(60, 200));
    expect(viewer, findsNothing);
  });

  group('full screen', () {
    Future<void> open(WidgetTester tester) async {
      await pushVideo(tester, size: const Size(915, 412));
      await tester.tap(find.byTooltip('Full screen'));
      await tester.pumpAndSettle();
      expect(fullscreen, findsOneWidget);
    }

    testWidgets('a swipe down leaves it for the viewer, still loaded', (
      tester,
    ) async {
      await open(tester);
      await swipe(tester, const Offset(0, 180));
      expect(fullscreen, findsNothing);
      expect(viewer, findsOneWidget);
      expect(platform.disposed, isEmpty);
    });

    testWidgets("a swipe from the system's edge is the system's", (
      tester,
    ) async {
      tester.view.systemGestureInsets = const FakeViewPadding(top: 32);
      await open(tester);
      await swipe(tester, const Offset(0, 250), from: const Offset(450, 10));
      expect(fullscreen, findsOneWidget);
    });
  });

  group('reduced motion', () {
    for (final fromPlatform in [true, false]) {
      final flag = fromPlatform ? 'reduceMotion' : 'disableAnimations';
      testWidgets('$flag follows without shrinking or springing, and closes', (
        tester,
      ) async {
        if (fromPlatform) reduceMotion(tester);
        await pushVideo(tester, disableAnimations: !fromPlatform);
        final before = rect(tester);
        final gesture = await drag(tester, const Offset(0, 100));
        expect(rect(tester).size, before.size);
        expect(rect(tester).top, greaterThan(before.top));
        await gesture.up();
        await tester.pump();
        expect(rect(tester), before);

        final closing = await drag(tester, const Offset(0, 200));
        final held = rect(tester);
        await closing.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(rect(tester).height, held.height);
        await tester.pumpAndSettle();
        expect(viewer, findsNothing);
      });
    }
  });

  group('inside the photo viewer', () {
    /// Opens the photo viewer and steps onto the video beside the photo.
    Future<void> openPhotos(WidgetTester tester) async {
      await push(
        tester,
        ImageViewerPage(
          name: 'first.jpg',
          imageCount: 3,
          loadBytes: (_, {serial}) async => Uint8List(0),
          onLoadImage: (_) async => (null, 'next.jpg', null, null),
          videoAt: (i) => i == 1 ? (url: url, name: 'clip.mp4') : null,
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
    }

    testWidgets("a swipe on the video's page closes the photo viewer", (
      tester,
    ) async {
      await openPhotos(tester);
      expect(
        find.byKey(const ValueKey('image_viewer_video_play')),
        findsOneWidget,
      );
      await swipe(
        tester,
        const Offset(0, 200),
        from: tester.getCenter(find.byType(PageView)),
      );
      expect(find.byType(ImageViewerPage), findsNothing);
    });

    testWidgets('a swipe on the playing video goes back to its page', (
      tester,
    ) async {
      await openPhotos(tester);
      await tester.tap(find.byKey(const ValueKey('image_viewer_video_play')));
      await load(tester);
      await swipe(tester, const Offset(0, 200));
      expect(viewer, findsNothing);
      expect(find.byType(ImageViewerPage), findsOneWidget);
      await expectPlayerGone(tester);
    });
  });
}
