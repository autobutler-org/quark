import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/photos/photo_markup_canvas/photo_markup_painter.dart';

const _gray = Color(0xFF808080);

/// Paints [mark] over a 200 × 100 gray photo and returns its pixels.
Future<ByteData> _paint(PhotoMarkupMark mark) async {
  final photoRecorder = ui.PictureRecorder();
  ui.Canvas(
    photoRecorder,
  ).drawRect(const Rect.fromLTWH(0, 0, 200, 100), Paint()..color = _gray);
  final photo = photoRecorder.endRecording().toImageSync(200, 100);
  final recorder = ui.PictureRecorder();
  PhotoMarkupPainter(
    image: photo,
    rect: const Rect.fromLTWH(0, 0, 200, 100),
    marks: [mark],
  ).paint(ui.Canvas(recorder), const Size(200, 100));
  final out = recorder.endRecording().toImageSync(200, 100);
  final bytes = (await out.toByteData())!;
  photo.dispose();
  out.dispose();
  return bytes;
}

bool _isRed(ByteData px, int x, int y) {
  final i = 4 * (y * 200 + x);
  return px.getUint8(i) > 200 && px.getUint8(i + 1) < 60;
}

void main() {
  test(
    'a line drawn with pressure is as wide at each point as it pressed',
    () async {
      // 0.2 of the 200-pixel long side: 4 pixels wide at the left end, 40 at
      // the right.
      final px = await _paint(
        const PhotoMarkupMark(
          tool: PhotoMarkupTool.pen,
          points: [Offset(0.2, 0.5), Offset(0.8, 0.5)],
          color: Color(0xFFFF0000),
          width: 0.2,
          pressures: [0.1, 1],
        ),
      );
      expect(_isRed(px, 40, 50), isTrue);
      expect(_isRed(px, 40, 40), isFalse);
      expect(_isRed(px, 160, 50), isTrue);
      expect(_isRed(px, 160, 34), isTrue);
      expect(_isRed(px, 160, 66), isTrue);
      // Halfway, it is about 22 pixels wide.
      expect(_isRed(px, 100, 41), isTrue);
      expect(_isRed(px, 100, 36), isFalse);
    },
  );

  test('a line drawn without pressure is as wide all along', () async {
    final px = await _paint(
      const PhotoMarkupMark(
        tool: PhotoMarkupTool.pen,
        points: [Offset(0.2, 0.5), Offset(0.8, 0.5)],
        color: Color(0xFFFF0000),
        width: 0.2,
      ),
    );
    expect(_isRed(px, 40, 34), isTrue);
    expect(_isRed(px, 160, 34), isTrue);
  });
}
