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

    test('clamps healed RGB channels to premultiplied alpha', () {
      const tw = 32, th = 32;
      final img = Uint8List(4 * tw * th);
      for (var y = 0; y < th; y++) {
        for (var x = 0; x < tw; x++) {
          final i = 4 * (y * tw + x);
          if (x < 16) {
            // Bright opaque ring around spot at (8, 16).
            img[i] = 255;
            img[i + 1] = 255;
            img[i + 2] = 255;
            img[i + 3] = 255;
          } else {
            // Dark opaque ring around source at (24, 16) -> large positive shift.
            img[i] = 20;
            img[i + 1] = 20;
            img[i + 2] = 20;
            img[i + 3] = 255;
          }
        }
      }
      // Semi-transparent premultiplied pixels inside both spot and source.
      for (var y = 14; y < 18; y++) {
        for (var x = 6; x < 10; x++) {
          final i = 4 * (y * tw + x);
          img[i] = 10;
          img[i + 1] = 10;
          img[i + 2] = 10;
          img[i + 3] = 60;
        }
        for (var x = 22; x < 26; x++) {
          final i = 4 * (y * tw + x);
          img[i] = 40;
          img[i + 1] = 30;
          img[i + 2] = 20;
          img[i + 3] = 60;
        }
      }
      final out = PhotoRetouchRenderer.render(img, tw, th, const [
        PhotoRetouchRegion(
          effect: PhotoRetouchEffect.heal,
          shape: PhotoRetouchShape.stroke,
          points: [Offset(8 / tw, 16 / th)],
          brush: PhotoRetouchBrush(size: 8 / tw, hardness: 1),
          offset: Offset(16 / tw, 0),
        ),
      ]);
      for (var p = 0; p < tw * th; p++) {
        final a = out[4 * p + 3];
        expect(out[4 * p], lessThanOrEqualTo(a));
        expect(out[4 * p + 1], lessThanOrEqualTo(a));
        expect(out[4 * p + 2], lessThanOrEqualTo(a));
      }
    });
  });

  group('PhotoRetouchRenderer.findHealOffset', () {
    // A 120 × 80 photo, dark on the left half and light on the right, with
    // a red spot on the light half near the edge between them.
    Uint8List photo({bool spot = true}) {
      const w = 120, h = 80;
      final out = Uint8List(4 * w * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final i = 4 * (y * w + x);
          final light = x >= 60;
          final red =
              spot &&
              (x + 0.5 - 70) * (x + 0.5 - 70) +
                      (y + 0.5 - 40) * (y + 0.5 - 40) <
                  16;
          out[i] = red ? 220 : (light ? 200 : 40);
          out[i + 1] = red ? 20 : (light ? 190 + y ~/ 10 : 50);
          out[i + 2] = red ? 30 : (light ? 180 : 60);
          out[i + 3] = 255;
        }
      }
      return out;
    }

    const brush = PhotoRetouchBrush(size: 10 / 120, hardness: 0.8);
    const spot = [Offset(70 / 120, 40 / 80)];

    test('takes the patch from the side that matches the ring', () {
      final offset = PhotoRetouchRenderer.findHealOffset(
        photo(),
        120,
        80,
        spot,
        brush,
      )!;
      final dx = (offset.dx * 120).round(), dy = (offset.dy * 80).round();
      // The ring reaches 7.5 pixels from the spot's middle: the source's
      // ring is wholly on the light half and clear of the spot's.
      expect(70 + dx - 8, greaterThanOrEqualTo(60));
      expect(dx.abs() >= 16 || dy.abs() >= 16, isTrue);

      // Healed with that offset, the spot is the light background again.
      final healed = PhotoRetouchRenderer.render(photo(), 120, 80, [
        PhotoRetouchRegion(
          effect: PhotoRetouchEffect.heal,
          shape: PhotoRetouchShape.stroke,
          points: spot,
          brush: brush,
          offset: offset,
        ),
      ]);
      final clean = photo(spot: false);
      for (var y = 36; y < 44; y++) {
        for (var x = 66; x < 74; x++) {
          for (var c = 0; c < 3; c++) {
            final i = 4 * (y * 120 + x) + c;
            expect((healed[i] - clean[i]).abs(), lessThanOrEqualTo(2));
          }
        }
      }
    });

    test('is deterministic, and prefers the nearest of equal patches', () {
      final flat = Uint8List(4 * 64 * 64)..fillRange(0, 4 * 64 * 64, 128);
      const dab = PhotoRetouchBrush(size: 0.1);
      final first = PhotoRetouchRenderer.findHealOffset(flat, 64, 64, const [
        Offset(0.5, 0.5),
      ], dab);
      final again = PhotoRetouchRenderer.findHealOffset(flat, 64, 64, const [
        Offset(0.5, 0.5),
      ], dab);
      expect(first, again);
      // Every patch on a flat photo matches; the nearest that clears the
      // spot's ring box, 12 pixels across, is 12 up, the first in rows from
      // the top of the four equally near.
      expect(first, const Offset(0, -12 / 64));
    });

    test('finds nothing when no patch fits on the photo', () {
      final flat = Uint8List(4 * 16 * 16);
      expect(
        PhotoRetouchRenderer.findHealOffset(flat, 16, 16, const [
          Offset(0.5, 0.5),
        ], const PhotoRetouchBrush(size: 0.25)),
        isNull,
      );
    });

    test('returns null for empty points or zero dimensions', () {
      final flat = Uint8List(4 * 16 * 16);
      expect(
        PhotoRetouchRenderer.findHealOffset(flat, 16, 16, const [], brush),
        isNull,
      );
      expect(
        PhotoRetouchRenderer.findHealOffset(Uint8List(0), 0, 16, spot, brush),
        isNull,
      );
      expect(
        PhotoRetouchRenderer.findHealOffset(Uint8List(0), 16, 0, spot, brush),
        isNull,
      );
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

    test('heal paints a stroke with a brush and finds its own source', () {
      expect(PhotoRetouchEffect.heal.lockedShape, PhotoRetouchShape.stroke);
      expect(PhotoRetouchEffect.heal.hasStrength, isFalse);
      expect(PhotoRetouchEffect.heal.hasBrush, isTrue);
      expect(PhotoRetouchEffect.heal.picksSource, isFalse);
      expect(PhotoRetouchEffect.clone.picksSource, isTrue);
    });

    test('a stroke moves its source with its offset', () {
      const heal = PhotoRetouchRegion(
        effect: PhotoRetouchEffect.heal,
        shape: PhotoRetouchShape.stroke,
        points: [Offset(0.5, 0.25), Offset(0.6, 0.3)],
        brush: PhotoRetouchBrush(size: 0.05),
        offset: Offset(-0.25, 0.5),
      );
      expect(heal.source, const Offset(0.25, 0.75));
      final moved = heal.withOffset(const Offset(0.25, 0));
      expect(moved.source, const Offset(0.75, 0.25));
      expect(moved.points, heal.points);
      expect(moved.brush, heal.brush);
      expect(moved.effect, PhotoRetouchEffect.heal);
      expect(ellipse.source, isNull);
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
