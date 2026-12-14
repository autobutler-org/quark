import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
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

const _line = PhotoMarkupMark(
  tool: PhotoMarkupTool.pen,
  points: [Offset(0.1, 0.5), Offset(0.9, 0.5)],
  color: Color(0xFFE53935),
  width: 0.02,
);

void main() {
  late ui.Image photo;
  setUp(() => photo = _photo());
  tearDown(() => photo.dispose());

  const canvas = ValueKey('photo_markup_canvas');

  Widget build({
    ui.Image? image,
    String? error,
    List<PhotoMarkupMark> marks = const [],
    PhotoMarkupTool tool = PhotoMarkupTool.pen,
    void Function(List<Offset> points, List<double>? pressures)? onDrawn,
    ValueChanged<int>? onErased,
    PhotoMarkupSignature? signature,
    ValueChanged<Rect>? onPlaced,
  }) => PhotoMarkupCanvas(
    image: image,
    error: error,
    marks: marks,
    tool: tool,
    color: const Color(0xFF1E88E5),
    onMarkDrawn: onDrawn ?? (_, _) {},
    onMarkErased: onErased ?? (_) {},
    signature: signature,
    onSignaturePlaced: onPlaced,
  );

  testWidgets('shows a loader until the photo is decoded', (tester) async {
    await pumpAt(tester, build());
    expect(find.byType(QuarkLoader), findsOneWidget);
  });

  testWidgets('shows the error in place of the photo', (tester) async {
    await pumpAt(tester, build(error: "Couldn't load the photo."));
    expect(find.text("Couldn't load the photo."), findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);
  });

  testBothViewports('a pen drag draws a line along it', (tester, size) async {
    final drawn = <List<Offset>>[];
    await pumpAt(
      tester,
      build(
        image: photo,
        marks: const [_line],
        onDrawn: (points, _) => drawn.add(points),
      ),
      size: size,
    );
    final center = tester.getCenter(find.byKey(canvas));
    final gesture = await tester.startGesture(center - const Offset(40, 20));
    for (var i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(10, 5));
    }
    await gesture.up();
    await tester.pump();

    expect(drawn, hasLength(1));
    expect(drawn.single.length, greaterThan(3));
    for (final p in drawn.single) {
      expect(p.dx, inInclusiveRange(0, 1));
      expect(p.dy, inInclusiveRange(0, 1));
    }
    expect(drawn.single.first.dx, lessThan(drawn.single.last.dx));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a stylus drag sends how hard it pressed at each point', (
    tester,
  ) async {
    final drawn = <(List<Offset>, List<double>?)>[];
    await pumpAt(
      tester,
      build(image: photo, onDrawn: (points, p) => drawn.add((points, p))),
    );
    final center = tester.getCenter(find.byKey(canvas));
    // A stylus reporting pressure from 0 to 4, as an Apple Pencil does,
    // pressing harder as it goes.
    const pointer = 7;
    var at = center - const Offset(40, 0);
    await tester.sendEventToBinding(
      PointerDownEvent(
        pointer: pointer,
        kind: PointerDeviceKind.stylus,
        position: at,
        pressure: 0.4,
        pressureMin: 0,
        pressureMax: 4,
      ),
    );
    for (var i = 1; i <= 8; i++) {
      at += const Offset(10, 0);
      await tester.sendEventToBinding(
        PointerMoveEvent(
          pointer: pointer,
          kind: PointerDeviceKind.stylus,
          position: at,
          delta: const Offset(10, 0),
          pressure: 0.4 + i * 0.4,
          pressureMin: 0,
          pressureMax: 4,
        ),
      );
    }
    await tester.sendEventToBinding(
      PointerUpEvent(
        pointer: pointer,
        kind: PointerDeviceKind.stylus,
        position: at,
        pressureMin: 0,
        pressureMax: 4,
      ),
    );
    await tester.pump();

    final (points, pressures) = drawn.single;
    expect(pressures, isNotNull);
    expect(pressures, hasLength(points.length));
    expect(pressures!.first, closeTo(0.1, 1e-9));
    expect(pressures.last, closeTo(0.9, 1e-9));
    for (var i = 1; i < pressures.length; i++) {
      expect(pressures[i], greaterThan(pressures[i - 1]));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a mouse drag sends no pressures', (tester) async {
    final drawn = <(List<Offset>, List<double>?)>[];
    await pumpAt(
      tester,
      build(image: photo, onDrawn: (points, p) => drawn.add((points, p))),
    );
    final center = tester.getCenter(find.byKey(canvas));
    final gesture = await tester.startGesture(
      center - const Offset(40, 0),
      kind: PointerDeviceKind.mouse,
    );
    for (var i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(10, 0));
    }
    await gesture.up();
    await tester.pump();

    final (points, pressures) = drawn.single;
    expect(points.length, greaterThan(3));
    expect(pressures, isNull);
  });

  testBothViewports('draws a line with pressure without error', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      build(
        image: photo,
        marks: const [
          PhotoMarkupMark(
            tool: PhotoMarkupTool.highlighter,
            points: [Offset(0.1, 0.5), Offset(0.5, 0.4), Offset(0.9, 0.5)],
            color: Color(0xFFE53935),
            width: 0.05,
            pressures: [0, 1, 0.3],
          ),
        ],
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a pen tap draws a dot', (tester) async {
    final drawn = <List<Offset>>[];
    await pumpAt(
      tester,
      build(image: photo, onDrawn: (points, _) => drawn.add(points)),
    );
    await tester.tap(find.byKey(canvas));
    await tester.pump();
    expect(drawn, hasLength(1));
    expect(drawn.single, hasLength(1));
  });

  testWidgets('an arrow spans from where the drag starts to where it ends', (
    tester,
  ) async {
    final drawn = <List<Offset>>[];
    await pumpAt(
      tester,
      build(
        image: photo,
        tool: PhotoMarkupTool.arrow,
        onDrawn: (points, _) => drawn.add(points),
      ),
    );
    final center = tester.getCenter(find.byKey(canvas));
    final gesture = await tester.startGesture(center - const Offset(50, 0));
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(10, 0));
    }
    await gesture.up();
    await tester.pump();
    final [tail, tip] = drawn.single;
    expect(tail.dx, lessThan(0.5));
    expect(tip.dx, greaterThan(0.5));
  });

  testWidgets('a slip of a rectangle draws nothing', (tester) async {
    final drawn = <List<Offset>>[];
    await pumpAt(
      tester,
      build(
        image: photo,
        tool: PhotoMarkupTool.rectangle,
        onDrawn: (points, _) => drawn.add(points),
      ),
    );
    final center = tester.getCenter(find.byKey(canvas));
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(40, 0));
    await gesture.moveBy(const Offset(2, 1));
    await gesture.up();
    await tester.pump();
    expect(drawn, isEmpty);
  });

  testWidgets('the eraser takes the mark it touches and draws nothing', (
    tester,
  ) async {
    final drawn = <List<Offset>>[];
    final erased = <int>[];
    await pumpAt(
      tester,
      build(
        image: photo,
        marks: const [_line],
        tool: PhotoMarkupTool.eraser,
        onDrawn: (points, _) => drawn.add(points),
        onErased: erased.add,
      ),
    );
    // The line runs through the middle of the photo.
    await tester.tap(find.byKey(canvas));
    await tester.pump();
    expect(erased, [0]);

    final center = tester.getCenter(find.byKey(canvas));
    await tester.tapAt(center + const Offset(0, 60));
    await tester.pump();
    expect(erased, [0]);
    expect(drawn, isEmpty);
  });

  const signature = PhotoMarkupSignature(
    strokes: [
      [Offset(0, 0.5), Offset(1, 0.5)],
    ],
  );

  testBothViewports('a signature tap places it centered at the tap width', (
    tester,
    size,
  ) async {
    final placed = <Rect>[];
    final drawn = <List<Offset>>[];
    await pumpAt(
      tester,
      build(
        image: photo,
        tool: PhotoMarkupTool.signature,
        signature: signature,
        onPlaced: placed.add,
        onDrawn: (points, _) => drawn.add(points),
      ),
      size: size,
    );
    await tester.tap(find.byKey(canvas));
    await tester.pump();
    expect(drawn, isEmpty);
    final box = placed.single;
    expect(box.center.dx, moreOrLessEquals(0.5, epsilon: 0.01));
    expect(box.center.dy, moreOrLessEquals(0.5, epsilon: 0.01));
    expect(box.width, moreOrLessEquals(PhotoMarkupSignature.tapWidth));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a signature drag sizes it from where it starts', (tester) async {
    final placed = <Rect>[];
    await pumpAt(
      tester,
      build(
        image: photo,
        tool: PhotoMarkupTool.signature,
        signature: signature,
        onPlaced: placed.add,
      ),
    );
    final center = tester.getCenter(find.byKey(canvas));
    final gesture = await tester.startGesture(center);
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(-20, 2));
    }
    await tester.pump();
    // The signature shows while it is sized.
    expect(tester.takeException(), isNull);
    await gesture.up();
    await tester.pump();
    final box = placed.single;
    expect(box.right, moreOrLessEquals(0.5, epsilon: 0.01));
    expect(box.top, moreOrLessEquals(0.5, epsilon: 0.01));
    expect(box.width, lessThan(PhotoMarkupSignature.tapWidth + 0.5));
    expect(box.width, greaterThan(0.1));
  });

  testWidgets('with no saved signature the signature tool does nothing', (
    tester,
  ) async {
    final placed = <Rect>[];
    final drawn = <List<Offset>>[];
    await pumpAt(
      tester,
      build(
        image: photo,
        tool: PhotoMarkupTool.signature,
        onPlaced: placed.add,
        onDrawn: (points, _) => drawn.add(points),
      ),
    );
    await tester.tap(find.byKey(canvas));
    await tester.drag(find.byKey(canvas), const Offset(60, 20));
    await tester.pump();
    expect(placed, isEmpty);
    expect(drawn, isEmpty);
  });
}
