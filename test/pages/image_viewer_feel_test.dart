import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark/widgets/image_viewer/image_viewer_app_bar.dart';
import 'package:quark/widgets/image_viewer/metadata_drawer.dart';
import 'package:quark/widgets/image_viewer/neighbor_photo.dart';
import 'package:quark_widgets/quark_widgets.dart' show QuarkLoader;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// #5723: the viewer's gestures worked, but nothing followed through. A photo
/// let go jumped home, one that closed jumped home first, the info drawer
/// could not be swiped away, and a zoomed landscape photo stayed in its strip.
void main() {
  const phone = Size(412, 915);
  late Uint8List landscape;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.teal, BlendMode.src);
    final image = await recorder.endRecording().toImage(1200, 900);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    landscape = png!.buffer.asUint8List();
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  late int closes;

  /// Pushes the viewer on photo 2 of 3. With [stays], asking it to close does
  /// nothing but count.
  Future<void> pushViewer(
    WidgetTester tester, {
    Size size = phone,
    bool stays = false,
    Future<Uint8List?> Function(int)? prefetch,
  }) async {
    closes = 0;
    setViewport(tester, size);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(body: Text('host')),
      ),
    );
    navigator.currentState!.push(
      MaterialPageRoute<bool>(
        builder: (_) => ImageViewerPage(
          bytes: landscape,
          name: 'first.jpg',
          initialIndex: 1,
          imageCount: 3,
          onLoadImage: (_) async => (landscape, 'next.jpg', null, null),
          onPrefetchImage: prefetch,
          onClose: stays ? () => closes++ : null,
        ),
      ),
    );
    await tester.runAsync(() async {
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
    });
    await tester.pumpAndSettle();
  }

  Finder viewer() => find.byType(ImageViewerPage);
  Finder photo() => find.byType(Image).first;
  Rect photoRect(WidgetTester tester) => tester.getRect(photo());

  /// Puts a finger on the photo and moves it by [delta], 10 pixels a frame.
  Future<TestGesture> drag(
    WidgetTester tester,
    Offset delta, {
    PointerDeviceKind kind = PointerDeviceKind.touch,
  }) async {
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PageView)),
      kind: kind,
    );
    final steps = (delta.distance / 10).ceil();
    for (var i = 0; i < steps; i++) {
      await gesture.moveBy(delta / steps.toDouble());
      await tester.pump(const Duration(milliseconds: 16));
    }
    return gesture;
  }

  Future<void> swipe(WidgetTester tester, Offset delta) async {
    await (await drag(tester, delta)).up();
    await tester.pumpAndSettle();
  }

  Future<void> tapPhoto(WidgetTester tester) async {
    await tester.tap(find.byType(PageView));
    await tester.pump(kDoubleTapTimeout);
    await tester.pumpAndSettle();
  }

  Future<void> doubleTap(WidgetTester tester, Offset at) async {
    await tester.tapAt(at);
    await tester.pump(kDoubleTapMinTime);
    await tester.tapAt(at);
    await tester.pumpAndSettle();
  }

  double zoom(WidgetTester tester) => tester
      .widget<InteractiveViewer>(find.byType(InteractiveViewer))
      .transformationController!
      .value
      .getMaxScaleOnAxis();

  double barOpacity(WidgetTester tester) => tester
      .widgetList<Opacity>(
        find.ancestor(
          of: find.byType(ImageViewerAppBar),
          matching: find.byType(Opacity),
        ),
      )
      .fold(1, (opacity, widget) => opacity * widget.opacity);

  void reduceMotion(WidgetTester tester) {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }

  group('swiping down', () {
    testWidgets('the photo follows, shrinks, and the bars fade', (
      tester,
    ) async {
      await pushViewer(tester);
      final before = photoRect(tester);
      final gesture = await drag(tester, const Offset(40, 160));

      final during = photoRect(tester);
      expect(during.center.dy, greaterThan(before.center.dy + 100));
      expect(during.center.dx, greaterThan(before.center.dx + 10));
      expect(during.width, lessThan(before.width));
      expect(barOpacity(tester), inExclusiveRange(0.2, 0.8));

      await gesture.moveBy(const Offset(0, -150));
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('let go early, it springs home instead of jumping', (
      tester,
    ) async {
      await pushViewer(tester);
      final before = photoRect(tester);
      final gesture = await drag(tester, const Offset(0, 100));
      final held = photoRect(tester).center.dy;
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      expect(
        photoRect(tester).center.dy,
        inExclusiveRange(before.center.dy + 1, held),
      );
      await tester.pumpAndSettle();
      expect(photoRect(tester), before);
      expect(barOpacity(tester), 1);
      expect(viewer(), findsOneWidget);
    });

    testWidgets('it closes from where the finger left it', (tester) async {
      await pushViewer(tester);
      final gesture = await drag(tester, const Offset(0, 200));
      final held = photoRect(tester).center.dy;
      await gesture.up();
      await tester.pump();
      expect(photoRect(tester).center.dy, greaterThanOrEqualTo(held - 1));
      await tester.pumpAndSettle();
      expect(viewer(), findsNothing);
    });

    testWidgets('a flick back up calls it off', (tester) async {
      await pushViewer(tester);
      final gesture = await drag(tester, const Offset(0, 300));
      for (var i = 0; i < 5; i++) {
        await gesture.moveBy(
          const Offset(0, -20),
          timeStamp: Duration(milliseconds: 1000 + i * 16),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up(timeStamp: const Duration(milliseconds: 1080));
      await tester.pumpAndSettle();
      expect(viewer(), findsOneWidget);
    });

    testWidgets('a touch the system takes away calls it off', (tester) async {
      await pushViewer(tester);
      final before = photoRect(tester);
      await (await drag(tester, const Offset(0, 250))).cancel();
      await tester.pumpAndSettle();
      expect(viewer(), findsOneWidget);
      expect(photoRect(tester), before);
    });

    testWidgets('a second finger landing mid-drag does not close or jump', (
      tester,
    ) async {
      await pushViewer(tester);
      final first = await drag(tester, const Offset(0, 80));
      final held = photoRect(tester);
      final second = await tester.startGesture(const Offset(100, 300));
      await second.moveBy(const Offset(0, 90));
      await tester.pump();
      expect(photoRect(tester), held);
      await second.up();
      await first.up();
      await tester.pumpAndSettle();
      expect(viewer(), findsOneWidget);
    });

    testWidgets('a mostly sideways drag turns the page, not the viewer', (
      tester,
    ) async {
      await pushViewer(tester);
      await swipe(tester, const Offset(-200, 140));
      expect(viewer(), findsOneWidget);
      expect(find.textContaining('3 of 3'), findsOneWidget);
    });

    testWidgets('a mostly downward drag closes, and turns no page', (
      tester,
    ) async {
      await pushViewer(tester, stays: true);
      await swipe(tester, const Offset(-120, 220));
      expect(closes, 1);
      expect(find.textContaining('2 of 3'), findsOneWidget);
    });

    testWidgets('a photo nobody closed comes back', (tester) async {
      await pushViewer(tester, stays: true);
      final before = photoRect(tester);
      await swipe(tester, const Offset(0, 250));
      expect(closes, 1);
      expect(photoRect(tester), before);
      expect(barOpacity(tester), 1);
    });

    for (final size in const [phone, Size(1280, 800)]) {
      testWidgets('a mouse drag moves nothing at ${size.width}', (
        tester,
      ) async {
        await pushViewer(tester, size: size);
        final before = photoRect(tester);
        final gesture = await drag(
          tester,
          const Offset(0, 300),
          kind: PointerDeviceKind.mouse,
        );
        expect(photoRect(tester), before);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(viewer(), findsOneWidget);
      });
    }

    testWidgets('a tablet closes on a swipe too', (tester) async {
      await pushViewer(tester, size: const Size(1024, 768));
      await swipe(tester, const Offset(0, 200));
      expect(viewer(), findsNothing);
    });

    testWidgets('reduced motion follows without shrinking or springing', (
      tester,
    ) async {
      reduceMotion(tester);
      await pushViewer(tester);
      final before = photoRect(tester);
      final gesture = await drag(tester, const Offset(0, 100));
      expect(photoRect(tester).size, before.size);
      expect(photoRect(tester).top, greaterThan(before.top));
      await gesture.up();
      await tester.pump();
      expect(photoRect(tester), before);
    });
  });

  group('info', () {
    testWidgets('a swipe up opens it, a swipe down closes only it', (
      tester,
    ) async {
      await pushViewer(tester);
      await swipe(tester, const Offset(0, -120));
      expect(find.byType(MetadataDrawer), findsOneWidget);

      final gesture = await tester.startGesture(const Offset(200, 200));
      for (var i = 0; i < 15; i++) {
        await gesture.moveBy(const Offset(0, 12));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.byType(MetadataDrawer), findsNothing);
      expect(viewer(), findsOneWidget);

      await swipe(tester, const Offset(0, 250));
      expect(viewer(), findsNothing);
    });

    testWidgets('dragging the drawer down closes it, on letting go', (
      tester,
    ) async {
      await pushViewer(tester);
      await tester.tap(find.byKey(const ValueKey('photo_viewer_action_info')));
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('photo_info_handle'))),
      );
      for (var i = 0; i < 20; i++) {
        await gesture.moveBy(const Offset(0, 12));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.byType(MetadataDrawer), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.byType(MetadataDrawer), findsNothing);
      expect(viewer(), findsOneWidget);
    });
  });

  group('a single tap', () {
    testWidgets('hides the bars, and the next shows them', (tester) async {
      await pushViewer(tester);
      final before = photoRect(tester);
      final close = find.byKey(const ValueKey('image_viewer_close'));
      await tapPhoto(tester);
      expect(close.hitTestable(), findsNothing);
      expect(photoRect(tester), before);
      await tapPhoto(tester);
      expect(close.hitTestable(), findsOneWidget);
    });

    testWidgets('leaves the bars up on a desktop', (tester) async {
      await pushViewer(tester, size: const Size(1280, 800));
      await tapPhoto(tester);
      expect(
        find.byKey(const ValueKey('image_viewer_close')).hitTestable(),
        findsOneWidget,
      );
    });
  });

  group('zoom', () {
    testWidgets('a landscape photo fills a portrait screen', (tester) async {
      await pushViewer(tester);
      final page = tester.getRect(find.byType(PageView));
      await doubleTap(tester, page.center);
      final zoomed = photoRect(tester);
      expect(zoomed.height, closeTo(page.height, 1));
      expect(tester.getRect(find.byType(InteractiveViewer)), page);
    });

    testWidgets('it animates in', (tester) async {
      await pushViewer(tester);
      final at = tester.getCenter(find.byType(PageView));
      await tester.tapAt(at);
      await tester.pump(kDoubleTapMinTime);
      await tester.tapAt(at);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final midway = zoom(tester);
      await tester.pumpAndSettle();
      expect(midway, inExclusiveRange(1, zoom(tester)));
    });

    testWidgets('it pans to the edges of the photo and no further', (
      tester,
    ) async {
      await pushViewer(tester);
      final page = tester.getRect(find.byType(PageView));
      await doubleTap(tester, page.center);
      await swipe(tester, const Offset(900, 300));
      expect(photoRect(tester).left, closeTo(page.left, 1));
      expect(photoRect(tester).top, closeTo(page.top, 1));
      expect(viewer(), findsOneWidget);
    });

    testWidgets('a pinch ending just above 1x settles back, and swipes work', (
      tester,
    ) async {
      await pushViewer(tester);
      final center = tester.getCenter(find.byType(PageView));
      final left = await tester.startGesture(center - const Offset(100, 0));
      final right = await tester.startGesture(center + const Offset(100, 0));
      for (var i = 0; i < 30; i++) {
        await left.moveBy(const Offset(-1, 0));
        await right.moveBy(const Offset(1, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      for (var i = 0; i < 26; i++) {
        await left.moveBy(const Offset(1, 0));
        await right.moveBy(const Offset(-1, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await left.up();
      await right.up();
      await tester.pumpAndSettle();
      expect(zoom(tester), 1);
      await swipe(tester, const Offset(-200, 0));
      expect(find.textContaining('3 of 3'), findsOneWidget);
    });

    testWidgets('a pinch goes past 2.5x, up to the ceiling', (tester) async {
      await pushViewer(tester);
      final center = tester.getCenter(find.byType(PageView));
      final left = await tester.startGesture(center - const Offset(10, 0));
      final right = await tester.startGesture(center + const Offset(10, 0));
      for (var i = 0; i < 18; i++) {
        await left.moveBy(const Offset(-10, 0));
        await right.moveBy(const Offset(10, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await left.up();
      await right.up();
      await tester.pumpAndSettle();
      expect(zoom(tester), greaterThan(2.5));
      expect(zoom(tester), lessThanOrEqualTo(ImageViewerConfig.maxZoomScale));
    });

    testWidgets('stepping on mid-zoom starts the next photo at 1x', (
      tester,
    ) async {
      await pushViewer(tester, size: const Size(1280, 800));
      final at = tester.getCenter(find.byType(PageView));
      await tester.tapAt(at);
      await tester.pump(kDoubleTapMinTime);
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.byTooltip('Next (→)'));
      await tester.pumpAndSettle();
      expect(find.text('3 / 3'), findsOneWidget);
      expect(zoom(tester), 1);
    });
  });

  testWidgets('a downloaded neighbor shows as it is dragged in', (
    tester,
  ) async {
    await pushViewer(tester, prefetch: (_) async => landscape);
    final gesture = await drag(tester, const Offset(-150, 0));
    expect(find.byType(NeighborPhoto), findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);
    await gesture.moveBy(const Offset(-100, 0));
    await tester.pump();
    await tester.pump();
    // Past half way the next photo is the one on screen, and the one being
    // left still shows.
    expect(find.byType(NeighborPhoto), findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
  });
}
