import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A PNG [width] by [height], encoded outside the fake async zone.
Future<MemoryImage> _png(WidgetTester tester, int width, int height) async {
  final bytes = await tester.runAsync(() async {
    final image = await createTestImage(width: width, height: height);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  return MemoryImage(bytes!);
}

/// Pumps a [PanoramaView] of [image] filling the screen, and waits for the
/// photo to decode.
Future<void> _pumpPanorama(
  WidgetTester tester,
  ImageProvider image, {
  Size size = wideViewport,
  bool reduceMotion = false,
  Stream<Offset>? lookDeltas,
}) async {
  await pumpAt(
    tester,
    Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: PanoramaView(image: image, lookDeltas: lookDeltas),
      ),
    ),
    size: size,
    scaffold: false,
  );
  await tester.runAsync(
    () => precacheImage(image, tester.element(find.byType(PanoramaView))),
  );
  await tester.pump();
  await tester.pump();
}

ScrollPosition _position(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byKey(const ValueKey('panorama_view')),
        matching: find.byType(Scrollable),
      ),
    )
    .position;

void main() {
  testBothViewports('opens a 6:1 panorama at full height, on its middle', (
    tester,
    size,
  ) async {
    final image = await _png(tester, 600, 100);
    await _pumpPanorama(tester, image, size: size);

    final shown = tester.getSize(find.byType(Image));
    expect(shown.height, size.height);
    expect(shown.width, closeTo(size.height * 6, 1));
    final position = _position(tester);
    expect(position.maxScrollExtent, greaterThan(0));
    expect(position.pixels, closeTo(position.maxScrollExtent / 2, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a drag pans along it, a mouse drag too', (tester) async {
    final image = await _png(tester, 600, 100);
    await _pumpPanorama(tester, image);
    final start = _position(tester).pixels;

    await tester.drag(
      find.byKey(const ValueKey('panorama_view')),
      const Offset(-300, 0),
    );
    await tester.pumpAndSettle();
    expect(_position(tester).pixels, greaterThan(start + 200));

    final afterTouch = _position(tester).pixels;
    await tester.drag(
      find.byKey(const ValueKey('panorama_view')),
      const Offset(300, 0),
      kind: ui.PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(_position(tester).pixels, lessThan(afterTouch - 200));
  });

  testWidgets('a fling keeps sliding', (tester) async {
    final image = await _png(tester, 600, 100);
    await _pumpPanorama(tester, image);
    final start = _position(tester).pixels;

    await tester.fling(
      find.byKey(const ValueKey('panorama_view')),
      const Offset(-100, 0),
      2000,
    );
    await tester.pumpAndSettle();
    expect(_position(tester).pixels, greaterThan(start + 150));
  });

  testWidgets('under reduced motion a fling stops where the drag ends', (
    tester,
  ) async {
    final image = await _png(tester, 600, 100);
    await _pumpPanorama(tester, image, reduceMotion: true);
    final start = _position(tester).pixels;

    await tester.fling(
      find.byKey(const ValueKey('panorama_view')),
      const Offset(-100, 0),
      2000,
    );
    await tester.pumpAndSettle();
    expect(_position(tester).pixels, closeTo(start + 100, 1));
  });

  testWidgets('lookDeltas pans horizontally and clamps within scroll bounds', (
    tester,
  ) async {
    final image = await _png(tester, 600, 100);
    final controller = StreamController<Offset>.broadcast();
    addTearDown(controller.close);
    await _pumpPanorama(tester, image, lookDeltas: controller.stream);
    expect(controller.hasListener, isTrue);

    final start = _position(tester).pixels;
    final max = _position(tester).maxScrollExtent;

    // Positive yaw pans right; pitch (dy) does not move the strip.
    controller.add(const Offset(0.5, 0.4));
    await tester.pump();
    final afterRight = _position(tester).pixels;
    expect(afterRight, greaterThan(start));

    controller.add(const Offset(0, 1.0));
    await tester.pump();
    expect(_position(tester).pixels, afterRight);

    // Clamps at the right and left ends.
    controller.add(const Offset(100, 0));
    await tester.pump();
    expect(_position(tester).pixels, closeTo(max, 1e-6));

    controller.add(const Offset(-100, 0));
    await tester.pump();
    expect(_position(tester).pixels, closeTo(0, 1e-6));
  });

  testWidgets('drag and lookDeltas add together seamlessly', (tester) async {
    final image = await _png(tester, 600, 100);
    final controller = StreamController<Offset>.broadcast();
    addTearDown(controller.close);
    await _pumpPanorama(
      tester,
      image,
      reduceMotion: true,
      lookDeltas: controller.stream,
    );
    final start = _position(tester).pixels;

    // Motion pans right first.
    controller.add(const Offset(0.3, 0));
    await tester.pump();
    final afterMotion = _position(tester).pixels;
    expect(afterMotion, greaterThan(start));

    // Simultaneous drag + motion adds both contributions.
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('panorama_view'))),
    );
    await gesture.moveBy(const Offset(-150, 0));
    await tester.pump();
    final midDrag = _position(tester).pixels;
    expect(midDrag, greaterThan(afterMotion));

    controller.add(const Offset(0.2, 0));
    await tester.pump();
    final afterMidMotion = _position(tester).pixels;
    expect(afterMidMotion, greaterThan(midDrag));

    await gesture.moveBy(const Offset(-100, 0));
    await tester.pump();
    expect(_position(tester).pixels, greaterThan(afterMidMotion));

    await gesture.up();
    await tester.pumpAndSettle();

    // Removing the stream cleanly cancels the subscription.
    await _pumpPanorama(tester, image);
    expect(controller.hasListener, isFalse);
  });
}
