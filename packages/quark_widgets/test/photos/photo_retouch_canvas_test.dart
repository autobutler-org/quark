import 'dart:math' as math;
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

const _box = PhotoRetouchRegion(
  effect: PhotoRetouchEffect.pixelate,
  shape: PhotoRetouchShape.rectangle,
  points: [Offset(0.4, 0.4), Offset(0.6, 0.6)],
);

void main() {
  late ui.Image photo;
  setUp(() => photo = _photo());
  tearDown(() => photo.dispose());

  const canvas = ValueKey('photo_retouch_canvas');

  Widget build({
    ui.Image? image,
    String? error,
    List<PhotoRetouchRegion> regions = const [],
    PhotoRetouchShape shape = PhotoRetouchShape.rectangle,
    ValueChanged<List<Offset>>? onDrawn,
    ValueChanged<int?>? onTapped,
    Offset? source,
    bool pickingSource = false,
    ValueChanged<Offset>? onSourcePicked,
    int? selected,
    ValueChanged<Offset>? onSourceMoved,
  }) => PhotoRetouchCanvas(
    image: image,
    error: error,
    regions: regions,
    shape: shape,
    onRegionDrawn: onDrawn ?? (_) {},
    onRegionTapped: onTapped ?? (_) {},
    source: source,
    brushSize: 0.1,
    pickingSource: pickingSource,
    onSourcePicked: onSourcePicked,
    selected: selected,
    onSourceMoved: onSourceMoved,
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

  testBothViewports('a drag draws a rectangle in fractions of the photo', (
    tester,
    size,
  ) async {
    final drawn = <List<Offset>>[];
    await pumpAt(
      tester,
      build(image: photo, onDrawn: drawn.add),
      size: size,
    );
    final center = tester.getCenter(find.byKey(canvas));
    final gesture = await tester.startGesture(center - const Offset(60, 40));
    for (var i = 0; i < 12; i++) {
      await gesture.moveBy(const Offset(10, 7));
    }
    await gesture.up();
    await tester.pump();

    expect(drawn, hasLength(1));
    final [a, b] = drawn.single;
    expect(a.dx, lessThan(0.5));
    expect(a.dy, lessThan(0.5));
    expect(b.dx, greaterThan(0.5));
    expect(b.dy, greaterThan(0.5));
    for (final p in drawn.single) {
      expect(p.dx, inInclusiveRange(0, 1));
      expect(p.dy, inInclusiveRange(0, 1));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a freehand drag draws its outline', (tester) async {
    final drawn = <List<Offset>>[];
    await pumpAt(
      tester,
      build(
        image: photo,
        shape: PhotoRetouchShape.freehand,
        onDrawn: drawn.add,
      ),
    );
    final center = tester.getCenter(find.byKey(canvas));
    final gesture = await tester.startGesture(center);
    for (final step in const [
      Offset(30, 0),
      Offset(30, 0),
      Offset(0, 30),
      Offset(0, 30),
      Offset(-30, 0),
      Offset(-30, 0),
    ]) {
      await gesture.moveBy(step);
    }
    await gesture.up();
    await tester.pump();

    expect(drawn, hasLength(1));
    expect(drawn.single.length, greaterThanOrEqualTo(3));
  });

  testWidgets('a slip of a drag draws nothing', (tester) async {
    final drawn = <List<Offset>>[];
    await pumpAt(tester, build(image: photo, onDrawn: drawn.add));
    final center = tester.getCenter(find.byKey(canvas));
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(40, 0));
    await gesture.moveBy(const Offset(2, 1));
    await gesture.up();
    await tester.pump();
    expect(drawn, isEmpty);
  });

  testWidgets('a tap picks the region under it, or none', (tester) async {
    final tapped = <int?>[];
    await pumpAt(
      tester,
      build(image: photo, regions: const [_box], onTapped: tapped.add),
    );
    final center = tester.getCenter(find.byKey(canvas));
    await tester.tapAt(center);
    await tester.tapAt(center + const Offset(300, 200));
    expect(tapped, [0, null]);
  });

  testWidgets('a tap in empty letterbox padding outside the photo deselects', (
    tester,
  ) async {
    const edgeBox = PhotoRetouchRegion(
      effect: PhotoRetouchEffect.blur,
      shape: PhotoRetouchShape.rectangle,
      points: [Offset(0, 0), Offset(0.3, 1)],
    );
    final tapped = <int?>[];
    // Photo is 300x200 (3:2); in a tall portrait viewport (400x800) there is
    // generous empty letterbox padding above and below the photo, and 16px
    // padding on the left edge where clamping would otherwise hit x=0.
    await pumpAt(
      tester,
      build(image: photo, regions: const [edgeBox], onTapped: tapped.add),
      size: const Size(400, 800),
    );
    final topLeft = tester.getTopLeft(find.byKey(canvas));
    await tester.tapAt(topLeft + const Offset(4, 4));
    expect(tapped, [null]);
  });

  testWidgets('a freehand slip smaller than minDrawn draws nothing', (
    tester,
  ) async {
    final drawn = <List<Offset>>[];
    await pumpAt(
      tester,
      build(
        image: photo,
        shape: PhotoRetouchShape.freehand,
        onDrawn: drawn.add,
      ),
    );
    final center = tester.getCenter(find.byKey(canvas));
    // Horizontal line of 5+ points: wide enough (>= 3 points after pan slop,
    // >= 3px steps), but height is 0 (< minDrawn).
    final gesture = await tester.startGesture(center);
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(10, 0));
    }
    await gesture.up();
    await tester.pump();
    expect(drawn, isEmpty);
  });

  testBothViewports('the brush tool picks a source, then paints a stroke', (
    tester,
    size,
  ) async {
    final picked = <Offset>[];
    final drawn = <List<Offset>>[];
    await pumpAt(
      tester,
      build(
        image: photo,
        shape: PhotoRetouchShape.stroke,
        pickingSource: true,
        onSourcePicked: picked.add,
        onDrawn: drawn.add,
      ),
      size: size,
    );
    final center = tester.getCenter(find.byKey(canvas));
    await tester.tapAt(center);
    expect(picked.single.dx, closeTo(0.5, 0.02));
    expect(picked.single.dy, closeTo(0.5, 0.02));

    Future<void> paint() async {
      final gesture = await tester.startGesture(center);
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(8, 3));
      }
      await gesture.up();
      await tester.pump();
    }

    await paint();
    expect(drawn, isEmpty, reason: 'a drag while picking paints nothing');

    await pumpAt(
      tester,
      build(
        image: photo,
        shape: PhotoRetouchShape.stroke,
        source: picked.single,
        onDrawn: drawn.add,
      ),
      size: size,
    );
    await paint();
    expect(drawn, hasLength(1));
    expect(drawn.single.length, greaterThanOrEqualTo(2));
    expect(drawn.single.last.dx, greaterThan(drawn.single.first.dx));
    expect(tester.takeException(), isNull);
  });

  testBothViewports("a tap under a stroke's brush picks it", (
    tester,
    size,
  ) async {
    const stroke = PhotoRetouchRegion(
      effect: PhotoRetouchEffect.clone,
      shape: PhotoRetouchShape.stroke,
      points: [Offset(0.3, 0.5), Offset(0.7, 0.5)],
      brush: PhotoRetouchBrush(size: 0.1),
      offset: Offset(0, -0.3),
    );
    final tapped = <int?>[];
    await pumpAt(
      tester,
      build(
        image: photo,
        regions: const [stroke],
        shape: PhotoRetouchShape.stroke,
        onTapped: tapped.add,
      ),
      size: size,
    );
    final rect = tester.getRect(find.byKey(canvas));
    final photoHeight =
        math.min(rect.width - 32, (rect.height - 32) * 1.5) / 1.5;
    await tester.tapAt(rect.center);
    await tester.tapAt(rect.center + Offset(0, photoHeight * 0.2));
    expect(tapped, [0, null]);
  });

  testBothViewports("a drag from a selected heal's source ring moves it", (
    tester,
    size,
  ) async {
    const heal = PhotoRetouchRegion(
      effect: PhotoRetouchEffect.heal,
      shape: PhotoRetouchShape.stroke,
      points: [Offset(0.5, 0.5)],
      brush: PhotoRetouchBrush(size: 0.1),
      offset: Offset(0.2, 0),
    );
    final moved = <Offset>[];
    final drawn = <List<Offset>>[];
    await pumpAt(
      tester,
      build(
        image: photo,
        regions: const [heal],
        selected: 0,
        shape: PhotoRetouchShape.stroke,
        onDrawn: drawn.add,
        onSourceMoved: moved.add,
      ),
      size: size,
    );
    final rect = tester.getRect(find.byKey(canvas));
    final photoWidth = math.min(rect.width - 32, (rect.height - 32) * 1.5);
    // The ring sits a fifth of the photo's width right of the heal.
    final ring = rect.center + Offset(photoWidth * 0.2, 0);
    final gesture = await tester.startGesture(ring);
    for (var i = 0; i < 4; i++) {
      await gesture.moveBy(Offset(0, photoWidth / 1.5 * 0.05));
    }
    await gesture.up();
    await tester.pump();
    expect(drawn, isEmpty, reason: 'moving the ring paints nothing');
    expect(moved.single.dx, closeTo(0.2, 0.01));
    expect(moved.single.dy, closeTo(0.2, 0.02));

    // A drag away from the ring paints a stroke as before.
    await tester.dragFrom(
      rect.center - Offset(photoWidth * 0.2, 0),
      const Offset(30, 10),
    );
    expect(drawn, hasLength(1));
    expect(moved, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'changing selected mid-source-drag cancels moving and skips onSourceMoved',
    (tester) async {
      const heal = PhotoRetouchRegion(
        effect: PhotoRetouchEffect.heal,
        shape: PhotoRetouchShape.stroke,
        points: [Offset(0.5, 0.5)],
        brush: PhotoRetouchBrush(size: 0.1),
        offset: Offset(0.2, 0),
      );
      final moved = <Offset>[];
      await pumpAt(
        tester,
        build(
          image: photo,
          regions: const [heal],
          selected: 0,
          shape: PhotoRetouchShape.stroke,
          onSourceMoved: moved.add,
        ),
      );
      final rect = tester.getRect(find.byKey(canvas));
      final photoWidth = math.min(rect.width - 32, (rect.height - 32) * 1.5);
      final ring = rect.center + Offset(photoWidth * 0.2, 0);
      final gesture = await tester.startGesture(ring);
      await gesture.moveBy(const Offset(0, 20));
      await tester.pump();

      await pumpAt(
        tester,
        build(
          image: photo,
          regions: const [heal],
          shape: PhotoRetouchShape.stroke,
          onSourceMoved: moved.add,
        ),
      );
      await gesture.moveBy(const Offset(0, 20));
      await gesture.up();
      await tester.pump();

      expect(moved, isEmpty);
    },
  );
}
