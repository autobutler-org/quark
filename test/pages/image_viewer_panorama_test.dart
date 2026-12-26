import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/gyroscope_service.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/widgets/image_viewer/current_photo.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/fake_thumbnail_store.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

class _FakeGyroscope implements GyroscopeSource {
  _FakeGyroscope({required this.available});

  final bool available;
  final StreamController<Offset> controller =
      StreamController<Offset>.broadcast();
  int listenCalls = 0;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Stream<Offset> lookDeltas() {
    listenCalls++;
    return controller.stream;
  }

  void dispose() => controller.close();
}

/// #4192: a panorama opens to pan along, a 360 photo opens as a sphere to look
/// around in, View flat shows either as its plain image, and an ordinary
/// photo opens as it always has.
void main() {
  // 64x64 solid PNG: the viewer needs real bytes to decode.
  final bytes = Uint8List.fromList(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3P'
      'QQkAAAgEsIttCIMZywi+hcEKLNXzWgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE'
      'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQELgvWNcGlSbHPawAAAABJRU5ErkJg'
      'gg==',
    ),
  );

  useFakeQuark();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThumbnailCacheManager.instance = FakeThumbnailStore.of(bytes);
  });

  /// A Quark describing the photo with [projection], or as flat without one.
  void fakeQuark(Map<String, Object>? projection) {
    answerWith((request) {
      if (request.url.path == '$apiBasePath/photos/metadata') {
        return http.Response(
          jsonEncode({
            'fileName': 'view.png',
            'fileSize': bytes.length,
            'mtime': 1700000000,
            'width': 64,
            'height': 64,
            'albums': <Object>[],
            'projection': ?projection,
          }),
          200,
        );
      }
      return http.Response('{}', 200);
    });
  }

  Future<void> open(
    WidgetTester tester, {
    GyroscopeSource? gyroscope,
    bool reduceMotion = false,
    Uint8List? photoBytes,
    int imageCount = 1,
    Future<(Uint8List?, String, String?, String?)> Function(int)? onLoadImage,
  }) async {
    setViewport(tester, const Size(390, 844));
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(390, 844),
            disableAnimations: reduceMotion,
          ),
          child: ImageViewerPage(
            bytes: photoBytes ?? bytes,
            name: 'view.png',
            relPath: 'Trip/view.png',
            imageCount: imageCount,
            onLoadImage: onLoadImage,
            gyroscope: gyroscope,
          ),
        ),
      ),
    );
    // Not pumpAndSettle: a sphere spins its loader until the photo decodes,
    // which a fake-async test never lets it do.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(ValueKey(key)));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> tapToggle(WidgetTester tester) =>
      tapKey(tester, 'panorama_badge_view_flat');

  Future<void> tapMotion(WidgetTester tester) =>
      tapKey(tester, 'panorama_badge_motion_look');

  testWidgets('a 360 photo opens as a sphere, and View flat shows it plain', (
    tester,
  ) async {
    fakeQuark({'kind': 'sphere', 'coverTop': 0.1, 'coverBottom': 0.9});
    await open(tester);

    final sphere = tester.widget<SphereView>(find.byType(SphereView));
    expect(sphere.coverTop, 0.1);
    expect(sphere.coverBottom, 0.9);
    expect(find.byType(CurrentPhoto), findsNothing);
    expect(find.text('360°'), findsOneWidget);

    await tapToggle(tester);
    expect(find.byType(SphereView), findsNothing);
    expect(find.byType(CurrentPhoto), findsOneWidget);
    expect(find.text('Look around'), findsOneWidget);

    await tapToggle(tester);
    expect(find.byType(SphereView), findsOneWidget);
    expect(find.text('View flat'), findsOneWidget);
  });

  testWidgets('a panorama opens to pan along, and View flat shows it plain', (
    tester,
  ) async {
    fakeQuark({'kind': 'panorama', 'coverTop': 0, 'coverBottom': 1});
    await open(tester);

    expect(find.byType(PanoramaView), findsOneWidget);
    expect(find.text('PANO'), findsOneWidget);

    await tapToggle(tester);
    expect(find.byType(PanoramaView), findsNothing);
    expect(find.byType(CurrentPhoto), findsOneWidget);
  });

  testWidgets('an ordinary photo opens as before, with no badge', (
    tester,
  ) async {
    fakeQuark(null);
    await open(tester);

    expect(find.byType(CurrentPhoto), findsOneWidget);
    expect(find.byType(PanoramaBadge), findsNothing);
    expect(find.byType(PanoramaView), findsNothing);
    expect(find.byType(SphereView), findsNothing);
  });

  testWidgets('hides motion look control when gyroscope is unavailable', (
    tester,
  ) async {
    final gyro = _FakeGyroscope(available: false);
    addTearDown(gyro.dispose);
    fakeQuark({'kind': 'sphere', 'coverTop': 0, 'coverBottom': 1});
    await open(tester, gyroscope: gyro);

    expect(find.byType(SphereView), findsOneWidget);
    expect(
      find.byKey(const ValueKey('panorama_badge_motion_look')),
      findsNothing,
    );
    expect(gyro.listenCalls, 0);
  });

  testWidgets(
    '360 photo motion look is off by default, drives view when enabled, adds with drag, and resets on View flat',
    (tester) async {
      final gyro = _FakeGyroscope(available: true);
      addTearDown(gyro.dispose);
      fakeQuark({'kind': 'sphere', 'coverTop': 0, 'coverBottom': 1});
      await open(tester, gyroscope: gyro);

      final motionToggle = find.byKey(
        const ValueKey('panorama_badge_motion_look'),
      );
      expect(motionToggle, findsOneWidget);
      expect(gyro.controller.hasListener, isFalse);

      // Emitting while off does not move the camera.
      gyro.controller.add(const Offset(0.5, 0.2));
      await tester.pump();
      final camera = tester.state<SphereViewState>(find.byType(SphereView));
      expect(camera.yaw, 0);

      // Toggling on subscribes and drives the sphere.
      await tapMotion(tester);
      expect(gyro.controller.hasListener, isTrue);
      gyro.controller.add(const Offset(0.4, 0.2));
      await tester.pump();
      expect(camera.yaw, closeTo(0.4, 1e-6));
      expect(camera.pitch, closeTo(0.2, 1e-6));

      // Dragging adds on top of phone motion.
      await tester.drag(find.byType(SphereView), const Offset(-100, 0));
      await tester.pump(const Duration(milliseconds: 100));
      final afterDrag = camera.yaw;
      expect(afterDrag, greaterThan(0.4));

      gyro.controller.add(const Offset(0.15, 0));
      await tester.pump();
      expect(camera.yaw, closeTo(afterDrag + 0.15, 0.05));

      // View flat hides the control and stops listening.
      await tapToggle(tester);
      expect(motionToggle, findsNothing);
      expect(gyro.controller.hasListener, isFalse);

      // Returning to Look around keeps motion look off until re-enabled.
      await tapToggle(tester);
      expect(motionToggle, findsOneWidget);
      expect(gyro.controller.hasListener, isFalse);
    },
  );

  testWidgets(
    'under reduced motion, motion look stays off by default but can be turned on',
    (tester) async {
      final gyro = _FakeGyroscope(available: true);
      addTearDown(gyro.dispose);
      fakeQuark({'kind': 'sphere', 'coverTop': 0, 'coverBottom': 1});
      await open(tester, gyroscope: gyro, reduceMotion: true);

      expect(
        find.byKey(const ValueKey('panorama_badge_motion_look')),
        findsOneWidget,
      );
      expect(gyro.controller.hasListener, isFalse);

      await tapMotion(tester);
      expect(gyro.controller.hasListener, isTrue);
      gyro.controller.add(const Offset(0.3, 0));
      await tester.pump();
      expect(
        tester.state<SphereViewState>(find.byType(SphereView)).yaw,
        closeTo(0.3, 1e-6),
      );
    },
  );

  testWidgets('panorama motion look pans the strip and resets on navigation', (
    tester,
  ) async {
    final wideBytes = await tester.runAsync(() async {
      final image = await createTestImage(width: 600, height: 100);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return data!.buffer.asUint8List();
    });
    final gyro = _FakeGyroscope(available: true);
    addTearDown(gyro.dispose);
    fakeQuark({'kind': 'panorama', 'coverTop': 0, 'coverBottom': 1});

    await open(
      tester,
      gyroscope: gyro,
      photoBytes: wideBytes,
      imageCount: 2,
      onLoadImage: (index) async =>
          (wideBytes, 'view_$index.png', 'Trip/view_$index.png', null),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    await tester.pump();

    expect(find.byType(PanoramaView), findsOneWidget);
    expect(gyro.controller.hasListener, isFalse);

    await tapMotion(tester);
    expect(gyro.controller.hasListener, isTrue);

    final scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(const ValueKey('panorama_view')),
        matching: find.byType(Scrollable),
      ),
    );
    final before = scrollable.position.pixels;
    gyro.controller.add(const Offset(0.4, 0));
    await tester.pump();
    expect(scrollable.position.pixels, greaterThan(before));

    // Navigating to another photo turns motion look off and unsubscribes.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(gyro.controller.hasListener, isFalse);
  });
}
