import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

ui.Image _photo() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const Rect.fromLTWH(0, 0, 300, 200),
    Paint()..color = const Color(0xFF808080),
  );
  return recorder.endRecording().toImageSync(300, 200);
}

void main() {
  late ui.Image photo;
  setUp(() => photo = _photo());
  tearDown(() => photo.dispose());

  Finder corner(int i) => find.byKey(ValueKey('photo_geometry_corner_$i'));

  testWidgets('shows a loader until the photo is decoded', (tester) async {
    await pumpAt(
      tester,
      PhotoGeometryCanvas(
        image: null,
        geometry: const PhotoGeometry(),
        editingCorners: false,
        onCornersChanged: (_) {},
      ),
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
  });

  testWidgets('shows the error in place of the photo', (tester) async {
    await pumpAt(
      tester,
      PhotoGeometryCanvas(
        image: null,
        error: "Couldn't load the photo.",
        geometry: const PhotoGeometry(),
        editingCorners: false,
        onCornersChanged: (_) {},
      ),
    );
    expect(find.text("Couldn't load the photo."), findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);
  });

  testWidgets('keeps the last preview while a newer one is drawn', (
    tester,
  ) async {
    await pumpAt(
      tester,
      PhotoGeometryCanvas(
        image: photo,
        isUpdating: true,
        error: "Couldn't show the photo.",
        geometry: const PhotoGeometry(),
        editingCorners: false,
        onCornersChanged: (_) {},
      ),
    );
    expect(
      find.byKey(const ValueKey('photo_geometry_canvas_updating')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('photo_geometry_canvas_error')),
      findsOneWidget,
    );
    expect(find.byType(CustomPaint), findsWidgets);
  });

  testBothViewports('fits the photo and its corners in the viewport', (
    tester,
    size,
  ) async {
    for (final editing in [false, true]) {
      await pumpAt(
        tester,
        PhotoGeometryCanvas(
          image: photo,
          geometry: const PhotoGeometry(vertical: 0.5, distortion: 0.4),
          editingCorners: editing,
          onCornersChanged: (_) {},
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(corner(0), editing ? findsOneWidget : findsNothing);
      if (!editing) continue;
      for (var i = 0; i < 4; i++) {
        final center = tester.getCenter(corner(i));
        expect(center.dx, inInclusiveRange(0, size.width));
        expect(center.dy, inInclusiveRange(0, size.height));
      }
    }
  });

  testWidgets('starts the corners from the keystone sliders', (tester) async {
    await pumpAt(
      tester,
      PhotoGeometryCanvas(
        image: photo,
        geometry: const PhotoGeometry(vertical: 1),
        editingCorners: true,
        onCornersChanged: (_) {},
      ),
    );
    final topLeft = tester.getCenter(corner(0));
    final bottomLeft = tester.getCenter(corner(3));
    expect(topLeft.dx, greaterThan(bottomLeft.dx + 50));
  });

  testWidgets('reports a dragged corner, and not one that crosses over', (
    tester,
  ) async {
    final reports = <List<Offset>>[];
    await pumpAt(
      tester,
      PhotoGeometryCanvas(
        image: photo,
        geometry: const PhotoGeometry(),
        editingCorners: true,
        onCornersChanged: reports.add,
      ),
    );
    await tester.drag(corner(0), const Offset(60, 40));
    expect(reports, isNotEmpty);
    final moved = reports.last;
    expect(moved[0].dx, greaterThan(0));
    expect(moved[0].dy, greaterThan(0));
    expect(moved.sublist(1), PhotoGeometry.fullFrame.sublist(1));

    reports.clear();
    // The top-left corner dragged past the bottom-right one.
    await tester.drag(corner(0), const Offset(1400, 900));
    for (final corners in reports) {
      expect(PhotoGeometry.isValidQuad(corners), isTrue);
    }
  });
}
