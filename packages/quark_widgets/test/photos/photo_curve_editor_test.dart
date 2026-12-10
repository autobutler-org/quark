import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The curve's area inside the editor: the square less half a handle all
/// round.
Rect curveArea(WidgetTester tester) => tester
    .getRect(find.byKey(const ValueKey('photo_curve_editor')))
    .deflate(PhotoCurveEditor.margin);

void main() {
  final lifted = PhotoCurve.identity.withPoint(const Offset(0.5, 0.7));

  Future<void> pump(
    WidgetTester tester,
    PhotoCurve curve, {
    ValueChanged<PhotoCurve>? onChanged,
    VoidCallback? onChangeEnd,
    Size size = wideViewport,
  }) => pumpAt(
    tester,
    SingleChildScrollView(
      child: PhotoCurveEditor(
        curve: curve,
        onChanged: onChanged ?? (_) {},
        onChangeEnd: onChangeEnd,
      ),
    ),
    size: size,
  );

  testBothViewports('draws a square with a handle on every point', (
    tester,
    size,
  ) async {
    await pump(tester, lifted, size: size);

    final square = tester.getSize(
      find.byKey(const ValueKey('photo_curve_editor')),
    );
    expect(square.width, square.height);
    expect(square.width, lessThanOrEqualTo(PhotoCurveEditor.maxSide));
    expect(square.width, lessThanOrEqualTo(size.width));
    for (var i = 0; i < 3; i++) {
      expect(find.byKey(ValueKey('photo_curve_point_$i')), findsOneWidget);
    }
    // The middle handle sits on its point: halfway across, 70% up.
    final box = curveArea(tester);
    final handle = tester.getCenter(
      find.byKey(const ValueKey('photo_curve_point_1')),
    );
    expect(handle.dx, closeTo(box.left + box.width * 0.5, 0.5));
    expect(handle.dy, closeTo(box.top + box.height * 0.3, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap places a point where it lands', (tester) async {
    PhotoCurve? changed;
    var ends = 0;
    await pump(
      tester,
      PhotoCurve.identity,
      onChanged: (c) => changed = c,
      onChangeEnd: () => ends++,
    );
    final box = curveArea(tester);
    await tester.tapAt(
      box.topLeft + Offset(box.width * 0.25, box.height * 0.5),
    );
    expect(changed?.points, hasLength(3));
    expect(changed!.points[1].dx, closeTo(0.25, 0.01));
    expect(changed!.points[1].dy, closeTo(0.5, 0.01));
    expect(ends, 1);
  });

  testWidgets('a full curve takes no more points', (tester) async {
    var full = PhotoCurve.identity;
    for (var i = 1; i < PhotoCurve.maxPoints - 1; i++) {
      full = full.withPoint(Offset(i / 16, i / 20));
    }
    PhotoCurve? changed;
    await pump(tester, full, onChanged: (c) => changed = c);
    final box = curveArea(tester);
    await tester.tapAt(
      box.topLeft + Offset(box.width * 0.97, box.height * 0.9),
    );
    expect(changed, isNull);
  });

  testWidgets('dragging a handle moves its point, and letting go ends it', (
    tester,
  ) async {
    PhotoCurve? changed;
    var ends = 0;
    await pump(
      tester,
      lifted,
      onChanged: (c) => changed = c,
      onChangeEnd: () => ends++,
    );
    final box = curveArea(tester);
    await tester.drag(
      find.byKey(const ValueKey('photo_curve_point_1')),
      Offset(0, box.height * 0.2),
    );
    // Let the handle's double-tap wait run out.
    await tester.pump(const Duration(seconds: 1));
    expect(changed!.points[1].dx, closeTo(0.5, 0.01));
    expect(changed!.points[1].dy, closeTo(0.5, 0.02));
    expect(ends, 1);
  });

  testWidgets(
    'a double-tap removes an interior point, but never either endpoint',
    (tester) async {
      PhotoCurve? changed;
      await pump(tester, lifted, onChanged: (c) => changed = c);

      // Endpoints cannot be removed even when more than two points exist.
      for (final index in [0, 2]) {
        changed = null;
        final end = find.byKey(ValueKey('photo_curve_point_$index'));
        await tester.tap(end);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(end);
        await tester.pumpAndSettle();
        expect(changed, isNull, reason: 'endpoint $index must stay');
      }

      // Interior points can be removed.
      final handle = find.byKey(const ValueKey('photo_curve_point_1'));
      await tester.tap(handle);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(handle);
      await tester.pumpAndSettle();
      expect(changed, PhotoCurve.identity);
    },
  );

  testBothViewports('meets tap target guidelines with interior points', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: PhotoCurveEditor(curve: lifted, onChanged: (_) {}),
        ),
      ),
      size: size,
    );
    await expectTapTargetGuidelines(tester);
  });

  testWidgets(
    'tapping the diagonal adds an anchor, and dragging across it keeps it',
    (tester) async {
      var adjustments = const PhotoAdjustments();
      await pumpAt(
        tester,
        StatefulBuilder(
          builder: (context, setState) => PhotoCurveEditor(
            curve: adjustments.curve(PhotoChannel.rgb),
            onChanged: (c) => setState(
              () => adjustments = adjustments.withCurve(PhotoChannel.rgb, c),
            ),
          ),
        ),
      );
      final box = curveArea(tester);
      // Tap right on the diagonal (0.5, 0.5).
      await tester.tapAt(
        box.topLeft + Offset(box.width * 0.5, box.height * 0.5),
      );
      await tester.pump();
      expect(adjustments.curve(PhotoChannel.rgb).points, hasLength(3));
      expect(find.byKey(const ValueKey('photo_curve_point_1')), findsOneWidget);

      // Drag from above the diagonal straight across (0.5, 0.5) to below it.
      adjustments = const PhotoAdjustments().withCurve(
        PhotoChannel.rgb,
        PhotoCurve.identity.withPoint(const Offset(0.5, 0.7)),
      );
      await pumpAt(
        tester,
        StatefulBuilder(
          builder: (context, setState) => PhotoCurveEditor(
            curve: adjustments.curve(PhotoChannel.rgb),
            onChanged: (c) => setState(
              () => adjustments = adjustments.withCurve(PhotoChannel.rgb, c),
            ),
          ),
        ),
      );
      final area = curveArea(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('photo_curve_point_1'))),
      );
      // Step across y = 0.5 (diagonal) down to y = 0.3.
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(Offset(0, area.height * 0.05));
        await tester.pump();
      }
      await gesture.up();
      await tester.pump(const Duration(seconds: 1));

      final points = adjustments.curve(PhotoChannel.rgb).points;
      expect(points, hasLength(3));
      expect(points[0], Offset.zero);
      expect(points[1].dx, closeTo(0.5, 0.02));
      expect(points[1].dy, closeTo(0.3, 0.04));
      expect(points[2], const Offset(1, 1));
    },
  );

  testWidgets(
    'short vertical handle drag inside a scrollable view moves the point',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      var curve = lifted;
      var ends = 0;
      await pumpAt(
        tester,
        StatefulBuilder(
          builder: (context, setState) => SingleChildScrollView(
            controller: scroll,
            child: Column(
              children: [
                PhotoCurveEditor(
                  curve: curve,
                  onChanged: (c) => setState(() => curve = c),
                  onChangeEnd: () => ends++,
                ),
                const SizedBox(height: 1200),
              ],
            ),
          ),
        ),
      );

      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('photo_curve_point_1'))),
      );
      // 24px upward vertical drag in 4px steps: crosses kTouchSlop (18px)
      // without reaching kPanSlop (36px), and would scroll the view down if
      // SingleChildScrollView won the arena.
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(0, -4));
        await tester.pump();
      }
      await gesture.up();
      await tester.pump(const Duration(seconds: 1));

      expect(scroll.offset, 0);
      expect(curve.points[1].dy, greaterThan(0.75));
      expect(ends, 1);

      // Double-tap removal still works inside the scrollable view.
      final handle = find.byKey(const ValueKey('photo_curve_point_1'));
      await tester.tap(handle);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(handle);
      await tester.pumpAndSettle();
      expect(curve, PhotoCurve.identity);
    },
  );
}
