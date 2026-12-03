import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/photos/sphere_view/sphere_painter.dart';

import '../support/pump.dart';

/// An equirectangular PNG, twice as wide as tall, encoded outside the fake
/// async zone.
Future<MemoryImage> _sphere(WidgetTester tester) async {
  final bytes = await tester.runAsync(() async {
    final image = await createTestImage(width: 128, height: 64);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  return MemoryImage(bytes!);
}

/// Pumps a [SphereView] of [image] filling the screen and waits for the
/// photo to decode.
Future<void> _pumpSphere(
  WidgetTester tester,
  ImageProvider image, {
  Size size = wideViewport,
  bool reduceMotion = false,
}) async {
  await pumpAt(
    tester,
    Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: SphereView(image: image),
      ),
    ),
    size: size,
    scaffold: false,
  );
  // Decode on the real event loop, then let the view's stream deliver it.
  await tester.runAsync(() async {
    await precacheImage(image, tester.element(find.byType(SphereView)));
    await Future<void>.delayed(const Duration(milliseconds: 10));
  });
  await tester.pump();
}

SphereViewState _camera(WidgetTester tester) =>
    tester.state<SphereViewState>(find.byType(SphereView));

/// Drags a finger [dx] pixels across the view in small steps, the way a
/// finger moves, so the reported motion follows the finger.
Future<void> _dragBy(WidgetTester tester, double dx, {double dy = 0}) async {
  final gesture = await tester.startGesture(
    tester.getCenter(find.byType(SphereView)),
  );
  // Past the slop first, then measure from there.
  await gesture.moveBy(Offset(dx.sign * 40, 0));
  await tester.pump();
  const steps = 40;
  for (var i = 0; i < steps; i++) {
    await gesture.moveBy(Offset((dx - dx.sign * 40) / steps, dy / steps));
    await tester.pump(const Duration(milliseconds: 16));
  }
  // Hold still before lifting, so the drag ends without a fling.
  await tester.pump(const Duration(milliseconds: 200));
  await gesture.up();
  await tester.pump();
}

void main() {
  testBothViewports('shows a spinner, then the sphere once decoded', (
    tester,
    size,
  ) async {
    final image = await _sphere(tester);
    await pumpAt(tester, SphereView(image: image), size: size);
    expect(find.byType(QuarkLoader), findsOneWidget);

    await tester.runAsync(() async {
      await precacheImage(image, tester.element(find.byType(SphereView)));
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump();

    expect(find.byType(QuarkLoader), findsNothing);
    final paint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byType(SphereView),
        matching: find.byType(CustomPaint),
      ),
    );
    expect(paint.painter, isA<SpherePainter>());
    expect(tester.getSize(find.byType(SphereView)), size);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a drag looks around, all the way round', (tester) async {
    final image = await _sphere(tester);
    await _pumpSphere(tester, image);
    final camera = _camera(tester);
    expect(camera.yaw, 0);
    final perPixel = camera.fieldOfView / wideViewport.height;

    // A quarter turn: dragging left turns the camera right.
    await _dragBy(tester, -(math.pi / 2) / perPixel);
    expect(camera.yaw, closeTo(math.pi / 2, 0.05));

    // Three more quarter turns bring it back where it started.
    for (var i = 0; i < 3; i++) {
      await _dragBy(tester, -(math.pi / 2) / perPixel);
    }
    expect(camera.yaw.abs(), lessThan(0.1));
    expect(camera.yaw, inInclusiveRange(-math.pi, math.pi));
  });

  testWidgets('looking up stops short of straight up', (tester) async {
    final image = await _sphere(tester);
    await _pumpSphere(tester, image);

    await _dragBy(tester, 0.001, dy: 5000);
    expect(_camera(tester).pitch, lessThan(math.pi / 2));
    expect(_camera(tester).pitch, greaterThan(math.pi / 2 - 0.1));
  });

  testWidgets('the mouse wheel zooms, within its limits', (tester) async {
    final image = await _sphere(tester);
    await _pumpSphere(tester, image);
    final start = _camera(tester).fieldOfView;

    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    final center = tester.getCenter(find.byType(SphereView));
    await tester.sendEventToBinding(pointer.hover(center));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -100)));
    await tester.pump();
    expect(_camera(tester).fieldOfView, lessThan(start));

    for (var i = 0; i < 50; i++) {
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, -500)));
    }
    await tester.pump();
    expect(
      _camera(tester).fieldOfView,
      closeTo(SphereView.minFieldOfView * math.pi / 180, 1e-9),
    );
  });

  testWidgets('a drag that ends moving keeps turning', (tester) async {
    final image = await _sphere(tester);
    await _pumpSphere(tester, image);

    await tester.fling(find.byType(SphereView), const Offset(-200, 0), 2000);
    final atRelease = _camera(tester).yaw;
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(_camera(tester).yaw, greaterThan(atRelease));
    await tester.pumpAndSettle();
  });

  testWidgets('under reduced motion it stops where the drag ends', (
    tester,
  ) async {
    final image = await _sphere(tester);
    await _pumpSphere(tester, image, reduceMotion: true);

    await tester.fling(find.byType(SphereView), const Offset(-200, 0), 2000);
    final atRelease = _camera(tester).yaw;
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(_camera(tester).yaw, atRelease);
  });
}
