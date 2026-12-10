import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The vectors the Quark's renderer is tested against
/// (`pkg/util/photoretouchutil`): the preview has to land on the same bytes,
/// or what a person sees is not what they save.
const _vectors = '../../pkg/util/photoretouchutil/testdata/vectors.json';

/// The test image the Go test draws, by the same formula.
Uint8List _pattern(int w, int h) {
  final out = Uint8List(4 * w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = 4 * (y * w + x);
      out[i] = (x * 37 + y * 11) % 256;
      out[i + 1] = (x * 5 + y * 53) % 256;
      out[i + 2] = (x * x + y * 7) % 256;
      out[i + 3] = 255;
    }
  }
  return out;
}

void main() {
  group('PhotoRetouchRenderer', () {
    final file =
        jsonDecode(File(_vectors).readAsStringSync()) as Map<String, dynamic>;
    final w = file['width'] as int, h = file['height'] as int;
    final source = _pattern(w, h);

    for (final c in (file['cases'] as List).cast<Map<String, dynamic>>()) {
      test('matches the Quark: ${c['name']}', () {
        final regions = [
          for (final r in ((c['retouch'] as Map)['regions'] as List))
            PhotoRetouchRegion.fromJson((r as Map).cast<String, Object?>()),
        ];
        final got = PhotoRetouchRenderer.render(source, w, h, regions);
        expect(base64Encode(got), c['rgba']);
      });
    }

    test('leaves the source bytes alone', () {
      final copy = Uint8List.fromList(source);
      PhotoRetouchRenderer.render(source, w, h, const [
        PhotoRetouchRegion(
          effect: PhotoRetouchEffect.pixelate,
          shape: PhotoRetouchShape.rectangle,
          points: [Offset.zero, Offset(1, 1)],
        ),
      ]);
      expect(source, copy);
    });

    test('floors match the Quark', () {
      expect(PhotoRetouchRenderer.blurSigma(4000, 1000, 60, 0), 16);
      expect(PhotoRetouchRenderer.blurSigma(4000, 400, 400, 0), 50);
      expect(PhotoRetouchRenderer.blurSigma(4000, 4000, 3000, 1), 120);
      expect(PhotoRetouchRenderer.blockSize(4000, 400, 400, 0), 67);
      expect(PhotoRetouchRenderer.blockSize(100, 10, 10, 0), 2);
    });
  });

  group('PhotoRetouchRegion', () {
    const ellipse = PhotoRetouchRegion(
      effect: PhotoRetouchEffect.blur,
      shape: PhotoRetouchShape.ellipse,
      points: [Offset(0.2, 0.2), Offset(0.6, 0.6)],
      strength: 0.5,
    );

    test('contains the points inside its shape only', () {
      expect(ellipse.contains(const Offset(0.4, 0.4)), isTrue);
      expect(ellipse.contains(const Offset(0.22, 0.22)), isFalse);
      const freehand = PhotoRetouchRegion(
        effect: PhotoRetouchEffect.pixelate,
        shape: PhotoRetouchShape.freehand,
        points: [Offset(0.1, 0.1), Offset(0.9, 0.1), Offset(0.1, 0.9)],
      );
      expect(freehand.contains(const Offset(0.2, 0.2)), isTrue);
      expect(freehand.contains(const Offset(0.8, 0.8)), isFalse);
    });

    test('red eye is locked to an ellipse and has no strength', () {
      expect(PhotoRetouchEffect.redEye.lockedShape, PhotoRetouchShape.ellipse);
      expect(PhotoRetouchEffect.redEye.hasStrength, isFalse);
      expect(PhotoRetouchEffect.blur.lockedShape, isNull);
      expect(PhotoRetouchEffect.pixelate.hasStrength, isTrue);
    });

    test('clone is locked to a stroke, with a brush and no strength', () {
      expect(PhotoRetouchEffect.clone.lockedShape, PhotoRetouchShape.stroke);
      expect(PhotoRetouchEffect.clone.hasStrength, isFalse);
      expect(PhotoRetouchEffect.clone.hasBrush, isTrue);
      expect(PhotoRetouchEffect.blur.hasBrush, isFalse);
      expect(PhotoRetouchShape.stroke.isOutline, isFalse);
    });

    test('a stroke contains what its round brush covers', () {
      const stroke = PhotoRetouchRegion(
        effect: PhotoRetouchEffect.clone,
        shape: PhotoRetouchShape.stroke,
        points: [Offset(0.2, 0.5), Offset(0.6, 0.5)],
        brush: PhotoRetouchBrush(size: 0.1),
        offset: Offset(0.1, -0.2),
      );
      expect(stroke.contains(const Offset(0.4, 0.5)), isTrue);
      expect(stroke.contains(const Offset(0.64, 0.5)), isTrue);
      expect(stroke.contains(const Offset(0.66, 0.5)), isFalse);
      // On a photo twice as wide as tall the brush reaches twice as far down,
      // in fractions of the height.
      expect(stroke.contains(const Offset(0.4, 0.58)), isFalse);
      expect(stroke.contains(const Offset(0.4, 0.58), aspect: 2), isTrue);
      expect(PhotoRetouchRegion.fromJson(stroke.toJson()), stroke);
      expect(stroke.toJson()['brush'], {
        'size': 0.1,
        'hardness': 0.5,
        'opacity': 1.0,
      });
    });

    test('round-trips through JSON', () {
      expect(PhotoRetouchRegion.fromJson(ellipse.toJson()), ellipse);
      expect(ellipse.toJson()['effect'], 'blur');
      expect(ellipse.toJson()['shape'], 'ellipse');
      expect(ellipse.toJson().containsKey('brush'), isFalse);
    });
  });
}
