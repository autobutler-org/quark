import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Shared geometry mapping vectors pinned between Go (`internal/photos`) and
/// Dart ([PhotoGeometryMapper]).
const _vectors = '../../internal/photos/testdata/geometry_vectors.json';

void main() {
  group('PhotoGeometry', () {
    test('changes nothing by default, and its full frame is no change', () {
      expect(const PhotoGeometry().isIdentity, isTrue);
      expect(const PhotoGeometry(cropToClean: true).isIdentity, isTrue);
      expect(
        const PhotoGeometry(corners: PhotoGeometry.fullFrame).isIdentity,
        isTrue,
      );
      expect(
        const PhotoGeometry(
          vertical: 0.5,
          horizontal: -0.3,
          corners: PhotoGeometry.fullFrame,
        ).isIdentity,
        isTrue,
      );
      expect(
        const PhotoGeometry(
          vertical: 0.5,
          corners: PhotoGeometry.fullFrame,
          distortion: 0.1,
        ).isIdentity,
        isFalse,
      );
      expect(const PhotoGeometry(corners: []).isIdentity, isTrue);
      expect(const PhotoGeometry(vertical: 0.5).isIdentity, isFalse);
      expect(const PhotoGeometry(horizontal: -0.5).isIdentity, isFalse);
      expect(
        const PhotoGeometry(
          corners: [Offset(0.1, 0), Offset(1, 0), Offset(1, 1), Offset(0, 1)],
        ).isIdentity,
        isFalse,
      );
      expect(const PhotoGeometry(vignette: 0.1).isIdentity, isFalse);
      expect(
        const PhotoGeometry(
          lensProfile: PhotoLensProfile(name: 'Empty'),
        ).isIdentity,
        isTrue,
      );
      expect(
        const PhotoGeometry(
          lensProfile: PhotoLensProfile(
            name: 'Canon EF 50mm f/1.8 STM',
            distortion: PhotoLensDistortion(
              model: PhotoLensDistortionModel.poly3,
              k1: -0.012,
              scale: 1.8027756377319946,
            ),
          ),
        ).isIdentity,
        isFalse,
      );
    });

    test('round-trips through JSON', () {
      const profile = PhotoLensProfile(
        name: 'Canon EF 16-35mm f/2.8L USM',
        distortion: PhotoLensDistortion(
          model: PhotoLensDistortionModel.ptlens,
          a: 0.016,
          b: -0.032,
          c: -0.028,
          scale: 1.8027756377319946,
        ),
        vignetting: PhotoLensVignetting(
          k1: -0.88,
          k2: 0.51,
          k3: -0.37,
          scale: 1,
        ),
      );
      const g = PhotoGeometry(
        vertical: 0.25,
        corners: [Offset(0, 0), Offset(1, 0.1), Offset(1, 1), Offset(0, 0.9)],
        distortion: -0.5,
        vignette: 0.2,
        lensProfile: profile,
        cropToClean: true,
      );
      expect(
        PhotoGeometry.fromJson(
          jsonDecode(jsonEncode(g.toJson())) as Map<String, dynamic>,
        ),
        g,
      );
      expect(g.lensOnly.lensProfile, profile);
      expect(g.copyWith(clearLensProfile: true).lensProfile, isNull);
      expect(const PhotoGeometry().toJson().containsKey('corners'), isFalse);
      expect(
        const PhotoGeometry().toJson().containsKey('lensProfile'),
        isFalse,
      );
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
      expect(
        PhotoGeometry.isValidQuad(const [
          Offset(0, 0),
          Offset(0.5, 0),
          Offset(1, 1e-16),
          Offset(0, 1),
        ]),
        isFalse,
      );
      expect(
        PhotoGeometry.isValidQuad(const [
          Offset(0, 0),
          Offset(0.5, 0),
          Offset(1, 1e-5),
          Offset(0, 1),
        ]),
        isFalse,
      );
      expect(
        PhotoGeometry.isValidQuad(const [
          Offset(double.nan, 0),
          Offset(1, 0),
          Offset(1, 1),
          Offset(0, 1),
        ]),
        isFalse,
      );
    });
  });

  group('PhotoGeometryMapper', () {
    final cases = (jsonDecode(File(_vectors).readAsStringSync()) as List)
        .cast<Map<String, dynamic>>();

    for (final c in cases) {
      test('matches the Quark: ${c['name']}', () {
        final geometry = PhotoGeometry.fromJson(
          (c['geometry'] as Map).cast<String, dynamic>(),
        );
        final mapper = PhotoGeometryMapper(
          geometry,
          (c['width'] as num).toDouble(),
          (c['height'] as num).toDouble(),
        );
        expect(mapper.crop, closeTo((c['crop'] as num).toDouble(), 1e-9));
        for (final pt in (c['points'] as List).cast<Map<String, dynamic>>()) {
          final input = (pt['in'] as List).cast<num>();
          final wantOut = (pt['out'] as List).cast<num>();
          final wantGain = (pt['gain'] as num).toDouble();
          final got = mapper.sourceFraction(
            input[0].toDouble(),
            input[1].toDouble(),
          );
          expect(got.x, closeTo(wantOut[0].toDouble(), 1e-9));
          expect(got.y, closeTo(wantOut[1].toDouble(), 1e-9));
          expect(got.gain, closeTo(wantGain, 1e-9));
        }
      });
    }
  });
}
