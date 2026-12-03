import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The vectors the Quark's renderer is tested against
/// (`pkg/util/photogeometryutil`): the preview has to land on the same
/// numbers, or what a person sees is not what they save.
const _vectors = '../../pkg/util/photogeometryutil/testdata/vectors.json';

void main() {
  group('PhotoGeometryMapper', () {
    final cases =
        (jsonDecode(File(_vectors).readAsStringSync()) as List<dynamic>)
            .cast<Map<String, dynamic>>();

    for (final c in cases) {
      test('matches the Quark: ${c['name']}', () {
        final geometry = PhotoGeometry.fromJson(
          c['geometry'] as Map<String, dynamic>,
        );
        final size = Size(
          (c['width'] as num).toDouble(),
          (c['height'] as num).toDouble(),
        );
        final mapper = PhotoGeometryMapper(geometry, size);
        expect(mapper.crop, closeTo((c['crop'] as num).toDouble(), 1e-9));
        for (final p in (c['points'] as List).cast<Map<String, dynamic>>()) {
          final input = (p['in'] as List).cast<num>();
          final out = (p['out'] as List).cast<num>();
          final s = mapper.sourceOfFrame(
            Offset(input[0].toDouble(), input[1].toDouble()),
          );
          expect(s.point.dx, closeTo(out[0].toDouble(), 1e-9), reason: '$p');
          expect(s.point.dy, closeTo(out[1].toDouble(), 1e-9), reason: '$p');
          expect(s.gain, closeTo((p['gain'] as num).toDouble(), 1e-9));
        }
      });
    }

    test('the preview mesh stays within a pixel of the exact mapping', () {
      // A 2048 px preview, the strongest settings at once.
      const size = Size(2048, 1536);
      final geometries = [
        const PhotoGeometry(distortion: 1, vertical: 1, cropToClean: true),
        const PhotoGeometry(distortion: -1, horizontal: -1),
        const PhotoGeometry(
          corners: [
            Offset(0.2, 0.05),
            Offset(0.95, 0.2),
            Offset(0.8, 0.9),
            Offset(0.05, 0.95),
          ],
          distortion: 0.5,
        ),
      ];
      for (final geometry in geometries) {
        final mapper = PhotoGeometryMapper(geometry, size);
        final mesh = PhotoGeometryMesh.build(mapper);
        var worst = 0.0;
        final random = math.Random(4206);
        for (var n = 0; n < 2000; n++) {
          final u = random.nextDouble(), v = random.nextDouble();
          final exact = mapper.sourceOf(Offset(u, v)).point;
          final meshed = _interpolate(mesh, u, v);
          worst = math.max(
            worst,
            math.max(
              (exact.dx - meshed.dx).abs() * size.width,
              (exact.dy - meshed.dy).abs() * size.height,
            ),
          );
        }
        expect(worst, lessThan(1), reason: '${geometry.toJson()}');
      }
    });
  });

  group('PhotoGeometry', () {
    test('changes nothing by default, and its full frame is no change', () {
      expect(const PhotoGeometry().isIdentity, isTrue);
      expect(const PhotoGeometry(cropToClean: true).isIdentity, isTrue);
      expect(
        const PhotoGeometry(corners: PhotoGeometry.fullFrame).isIdentity,
        isTrue,
      );
      expect(const PhotoGeometry(vignette: 0.1).isIdentity, isFalse);
    });

    test('round-trips through JSON', () {
      const g = PhotoGeometry(
        vertical: 0.25,
        corners: [Offset(0, 0), Offset(1, 0.1), Offset(1, 1), Offset(0, 0.9)],
        distortion: -0.5,
        vignette: 0.2,
        cropToClean: true,
      );
      expect(
        PhotoGeometry.fromJson(
          jsonDecode(jsonEncode(g.toJson())) as Map<String, dynamic>,
        ),
        g,
      );
      expect(const PhotoGeometry().toJson().containsKey('corners'), isFalse);
    });

    test('keystone sliders draw the edge they name toward the middle', () {
      final top = const PhotoGeometry(vertical: 1).perspectiveQuad;
      expect(top[0].dx, closeTo(0.175, 1e-12));
      expect(top[1].dx, closeTo(0.825, 1e-12));
      expect(top[2], const Offset(1, 1));
      final left = const PhotoGeometry(horizontal: -0.5).perspectiveQuad;
      expect(left[0].dy, closeTo(0.0875, 1e-12));
      expect(left[1], const Offset(1, 0));
    });

    test('accepts only convex corners inside the photo', () {
      expect(PhotoGeometry.isValidQuad(PhotoGeometry.fullFrame), isTrue);
      expect(
        PhotoGeometry.isValidQuad(const [
          Offset(0, 0),
          Offset(1, 1),
          Offset(1, 0),
          Offset(0, 1),
        ]),
        isFalse,
      );
      expect(
        PhotoGeometry.isValidQuad(const [
          Offset(0, 0),
          Offset(1, 0),
          Offset(0.3, 0.3),
          Offset(0, 1),
        ]),
        isFalse,
      );
      expect(
        PhotoGeometry.isValidQuad(const [
          Offset(-0.1, 0),
          Offset(1, 0),
          Offset(1, 1),
          Offset(0, 1),
        ]),
        isFalse,
      );
    });
  });
}

/// The source point the mesh draws at (u, v): the triangle of the cell
/// holding it, interpolated the way the GPU does.
Offset _interpolate(PhotoGeometryMesh mesh, double u, double v) {
  final n = mesh.cells;
  final i = math.min((u * n).floor(), n - 1);
  final j = math.min((v * n).floor(), n - 1);
  final tx = u * n - i, ty = v * n - j;
  final a = mesh.sources[j * (n + 1) + i];
  final b = mesh.sources[j * (n + 1) + i + 1];
  final c = mesh.sources[(j + 1) * (n + 1) + i];
  final d = mesh.sources[(j + 1) * (n + 1) + i + 1];
  // The cell is split along a-d into (a, b, d) and (a, d, c).
  if (tx >= ty) return a + (b - a) * (tx - ty) + (d - a) * ty;
  return a + (d - a) * tx + (c - a) * (ty - tx);
}
