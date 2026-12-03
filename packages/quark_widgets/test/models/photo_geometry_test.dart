import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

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
}
