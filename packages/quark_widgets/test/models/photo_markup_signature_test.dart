import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  const line = PhotoMarkupSignature(
    strokes: [
      [Offset(0, 0.5), Offset(1, 0.5)],
      [Offset(0.5, 0.25)],
    ],
    aspect: 4,
    width: 0.05,
  );
  const photo = Size(160, 120);

  test('round-trips through JSON', () {
    final json = line.toJson();
    expect(json['aspect'], 4);
    expect((json['strokes']! as List).length, 2);
    expect(PhotoMarkupSignature.fromJson(json), line);
    expect(PhotoMarkupSignature.fromJson(json).hashCode, line.hashCode);
  });

  test('placing it draws each stroke as a pen mark scaled into the box', () {
    const box = Rect.fromLTWH(0.1, 0.4, 0.8, 0.2);
    final marks = line.place(box, photo, const Color(0xFFE53935));
    expect(marks, hasLength(2));
    expect(marks.every((m) => m.tool == PhotoMarkupTool.pen), isTrue);
    expect(marks.first.points, [
      const Offset(0.1, 0.5),
      const Offset(0.9, 0.5),
    ]);
    expect(marks.last.points.single.dx, closeTo(0.5, 1e-9));
    expect(marks.last.points.single.dy, closeTo(0.45, 1e-9));
    // 0.05 of the box's 128 px long side, over the photo's 160 px.
    expect(marks.first.width, closeTo(0.04, 1e-9));
    expect(marks.first.color, const Color(0xFFE53935));
  });

  test('a tap box keeps the shape and stays on the photo', () {
    final box = line.boxAt(const Offset(0.5, 0.5), photo);
    expect(box.width, closeTo(PhotoMarkupSignature.tapWidth, 1e-9));
    expect(
      box.width * photo.width / (box.height * photo.height),
      closeTo(4, 1e-9),
    );
    expect(box.center.dx, closeTo(0.5, 1e-9));

    final corner = line.boxAt(const Offset(0.99, 0.99), photo);
    expect(corner.right, closeTo(1, 1e-9));
    expect(corner.bottom, closeTo(1, 1e-9));
    expect(corner.width, closeTo(PhotoMarkupSignature.tapWidth, 1e-9));
  });

  test('a drag box reaches toward the drag at the signature shape', () {
    const big = Size(400, 300);
    final box = line.boxSpanning(
      const Offset(0.5, 0.5),
      const Offset(0.4, 0.42),
      big,
    );
    // 40 px left, 24 px up: the 24 px reach at aspect 4 is 96 px wide.
    expect(box.right, closeTo(0.5, 1e-9));
    expect(box.bottom, closeTo(0.5, 1e-9));
    expect(box.width * big.width, closeTo(96, 1e-9));
    expect(box.height * big.height, closeTo(24, 1e-9));
  });

  test('a box too big for the photo shrinks onto it', () {
    final box = line.boxAt(const Offset(0.5, 0.5), photo, widthFraction: 3);
    expect(box.left, closeTo(0, 1e-9));
    expect(box.width, closeTo(1, 1e-9));
  });

  test('fromStrokes keeps what the Quark keeps', () {
    final long = [for (var i = 0; i < 2000; i++) Offset(i / 2000, 0.5)];
    final signature = PhotoMarkupSignature.fromStrokes([
      for (var i = 0; i < 40; i++) long,
      const [],
    ]);
    expect(signature.strokes, hasLength(PhotoMarkupSignature.maxStrokes));
    final total = signature.strokes.fold<int>(0, (n, s) => n + s.length);
    expect(total, lessThanOrEqualTo(PhotoMarkupSignature.maxPoints));
    expect(signature.strokes.first.last, long.last);
  });
}
