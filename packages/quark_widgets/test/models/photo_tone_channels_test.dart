// cspell:ignore scipy Pchip

import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  group('PhotoCurve', () {
    test('is the monotone cubic SciPy draws through the same points', () {
      // Expected values from scipy.interpolate.PchipInterpolator.
      final turn = PhotoCurve(const [
        Offset(0, 0),
        Offset(0.3, 0.6),
        Offset(0.6, 0.3),
        Offset(1, 1),
      ]);
      expect(turn.at(0.1), closeTo(0.311111111111, 1e-9));
      expect(turn.at(0.45), closeTo(0.45, 1e-9));
      expect(turn.at(0.8), closeTo(0.483928571429, 1e-9));

      final s = PhotoCurve(const [
        Offset(0, 0),
        Offset(0.25, 0.15),
        Offset(0.75, 0.85),
        Offset(1, 1),
      ]);
      expect(s.at(0.1), closeTo(0.04549787234, 1e-9));
      expect(s.at(0.5), closeTo(0.5, 1e-9));
      expect(s.at(0.9), closeTo(0.95450212766, 1e-9));
    });

    test('is flat past its ends and straight through two points', () {
      final c = PhotoCurve(const [Offset(0.2, 0.1), Offset(0.8, 0.9)]);
      expect(c.at(0), 0.1);
      expect(c.at(1), 0.9);
      expect(c.at(0.5), closeTo(0.5, 1e-12));
    });

    test('places, moves and removes points within its limits', () {
      var c = PhotoCurve.identity.withPoint(const Offset(0.5, 0.7));
      expect(c.points, const [Offset.zero, Offset(0.5, 0.7), Offset(1, 1)]);
      expect(c.isIdentity, isFalse);
      // Too close to a point in x.
      expect(c.withPoint(const Offset(0.505, 0.2)), c);

      // A point stays a gap inside its neighbors.
      final moved = c.withPointMoved(1, const Offset(1.4, -1));
      expect(moved.points[1].dx, closeTo(1 - PhotoCurve.minGap, 1e-12));
      expect(moved.points[1].dy, 0);

      c = c.withoutPoint(1);
      expect(c, PhotoCurve.identity);
      expect(c.withoutPoint(0), c, reason: 'two points stay');

      var full = PhotoCurve.identity;
      for (var i = 1; i < PhotoCurve.maxPoints - 1; i++) {
        full = full.withPoint(Offset(i / 16, i / 16));
      }
      expect(full.points, hasLength(PhotoCurve.maxPoints));
      expect(full.withPoint(const Offset(0.97, 0.5)), full);
      expect(full.isIdentity, isTrue);
    });

    test('reads only a curve the Quark would take', () {
      Object pt(num x, num y) => {'x': x, 'y': y};
      expect(
        PhotoCurve.fromJson([pt(0, 0), pt(0.5, 0.6), pt(1, 1)])?.at(0.5),
        closeTo(0.6, 1e-12),
      );
      expect(PhotoCurve.fromJson([pt(0, 0)]), isNull);
      expect(PhotoCurve.fromJson([pt(0, 0), pt(0, 1)]), isNull);
      expect(PhotoCurve.fromJson([pt(0, 0), pt(1, 1.5)]), isNull);
      expect(PhotoCurve.fromJson('rgb'), isNull);
    });

    test('moves vertically without throwing when neighbors leave no x room', () {
      // IEEE-754 rounding: 0.03 - 0.01 < 0.01 + 0.01 and 0.25 - 0.01 < 0.23 + 0.01.
      final low = PhotoCurve(const [
        Offset(0.01, 0.01),
        Offset(0.02, 0.02),
        Offset(0.03, 0.03),
      ]);
      final movedLow = low.withPointMoved(1, const Offset(0.5, 0.8));
      expect(movedLow.points[1].dx, 0.02);
      expect(movedLow.points[1].dy, 0.8);
      expect(movedLow.points[0].dx, lessThan(movedLow.points[1].dx));
      expect(movedLow.points[1].dx, lessThan(movedLow.points[2].dx));

      final mid = PhotoCurve(const [
        Offset(0.23, 0.2),
        Offset(0.24000000000000002, 0.5),
        Offset(0.25, 0.8),
      ]);
      final movedMid = mid.withPointMoved(1, const Offset(0.1, 0.9));
      expect(movedMid.points[1].dx, 0.24000000000000002);
      expect(movedMid.points[1].dy, 0.9);
      expect(movedMid.points[0].dx, lessThan(movedMid.points[1].dx));
      expect(movedMid.points[1].dx, lessThan(movedMid.points[2].dx));

      // Tight presets loaded from JSON where gaps are smaller than minGap.
      final tightLeft = PhotoCurve.fromJson(const [
        {'x': 0.0, 'y': 0.0},
        {'x': 0.005, 'y': 0.2},
        {'x': 0.01, 'y': 0.4},
        {'x': 1.0, 'y': 1.0},
      ])!;
      final movedStart = tightLeft.withPointMoved(0, const Offset(0.5, 0.1));
      expect(movedStart.points[0], const Offset(0.0, 0.1));
      expect(movedStart.points[0].dx, lessThan(movedStart.points[1].dx));

      final movedTight = tightLeft.withPointMoved(1, const Offset(0.5, 0.7));
      expect(movedTight.points[1], const Offset(0.005, 0.7));
      expect(movedTight.points[0].dx, lessThan(movedTight.points[1].dx));
      expect(movedTight.points[1].dx, lessThan(movedTight.points[2].dx));

      final tightRight = PhotoCurve.fromJson(const [
        {'x': 0.0, 'y': 0.0},
        {'x': 0.995, 'y': 0.8},
        {'x': 1.0, 'y': 1.0},
      ])!;
      final movedEnd = tightRight.withPointMoved(2, const Offset(0.5, 0.6));
      expect(movedEnd.points[2], const Offset(1.0, 0.6));
      expect(movedEnd.points[1].dx, lessThan(movedEnd.points[2].dx));
    });
  });

  group('PhotoLevel', () {
    test('knows the identity and what the Quark takes', () {
      expect(const PhotoLevel().isIdentity, isTrue);
      expect(const PhotoLevel(black: 0.1).isIdentity, isFalse);
      expect(const PhotoLevel(black: 0.6, white: 0.4).isValid, isFalse);
      expect(const PhotoLevel(gamma: 11).isValid, isFalse);
      expect(
        PhotoLevel.fromJson({'black': 0.1, 'white': 0.9, 'gamma': 2}),
        const PhotoLevel(black: 0.1, white: 0.9, gamma: 2),
      );
      expect(
        PhotoLevel.fromJson({'black': 0.9, 'white': 0.1, 'gamma': 1}),
        isNull,
      );
    });
  });
}
