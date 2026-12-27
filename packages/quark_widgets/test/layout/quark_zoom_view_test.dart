import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// #5730: pictures outside the photo viewer jumped to their zoomed size on a
/// double-tap, and could not tell the page around them they were zoomed in.
void main() {
  final view = find.byType(QuarkZoomView);
  late List<bool> changes;

  double scale(WidgetTester tester) => tester
      .widget<InteractiveViewer>(find.byType(InteractiveViewer))
      .transformationController!
      .value
      .getMaxScaleOnAxis();

  Future<void> pump(WidgetTester tester, {bool still = false}) {
    changes = [];
    return pumpAt(
      tester,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: still),
          child: QuarkZoomView(
            maxScale: 8,
            onZoomedInChanged: changes.add,
            child: const Center(child: SizedBox.square(dimension: 100)),
          ),
        ),
      ),
    );
  }

  Future<void> doubleTap(WidgetTester tester, Offset at) async {
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(at);
    await tester.pump();
  }

  Future<void> pinch(WidgetTester tester, double by) async {
    final center = tester.getCenter(view);
    final left = await tester.startGesture(center - const Offset(40, 0));
    final right = await tester.startGesture(center + const Offset(40, 0));
    // Past the slop first, so what follows is the zoom.
    for (var i = 1; i <= 10; i++) {
      await left.moveTo(center - Offset(40 + 40 * (by - 1) * i / 10, 0));
      await right.moveTo(center + Offset(40 + 40 * (by - 1) * i / 10, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await left.up();
    await right.up();
  }

  testWidgets('a double-tap zooms in by degrees around the tap, and back', (
    tester,
  ) async {
    await pump(tester);
    final at = tester.getTopLeft(view) + const Offset(60, 80);
    final scene = tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!;

    await doubleTap(tester, at);
    await tester.pump(const Duration(milliseconds: 60));
    expect(scale(tester), inExclusiveRange(1, QuarkZoomView.doubleTapScale));
    await tester.pumpAndSettle();
    expect(scale(tester), closeTo(QuarkZoomView.doubleTapScale, 0.001));
    expect(
      scene.toScene(const Offset(60, 80)),
      offsetMoreOrLessEquals(const Offset(60, 80), epsilon: 0.01),
    );
    expect(changes, [true]);

    await doubleTap(tester, at);
    await tester.pumpAndSettle();
    expect(scene.value, Matrix4.identity());
    expect(changes, [true, false]);
  });

  testWidgets('under reduced motion a double-tap lands at once', (
    tester,
  ) async {
    await pump(tester, still: true);
    await doubleTap(tester, tester.getCenter(view));
    expect(scale(tester), closeTo(QuarkZoomView.doubleTapScale, 0.001));
    await tester.pumpAndSettle();
  });

  testWidgets('a pinch zooms past what a double-tap does, up to the limit', (
    tester,
  ) async {
    await pump(tester);
    await pinch(tester, 4);
    await tester.pumpAndSettle();
    expect(scale(tester), greaterThan(2.5));
    expect(changes, [true]);
  });
}
