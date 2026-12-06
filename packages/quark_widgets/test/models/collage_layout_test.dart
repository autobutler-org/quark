import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  test('offers 2, 3, 4, 6 and 9 tile layouts, each within the canvas', () {
    expect(CollageLayout.all.map((l) => l.tiles.length).toSet(), {
      2,
      3,
      4,
      6,
      9,
    });
    for (final layout in CollageLayout.all) {
      final area = layout.tiles.fold<double>(
        0,
        (sum, t) => sum + t.width * t.height,
      );
      expect(area, closeTo(1, 1e-9), reason: layout.id);
      for (final tile in layout.tiles) {
        expect(const Rect.fromLTRB(0, 0, 1, 1).intersect(tile), tile);
      }
    }
    expect(CollageLayout.forPhotos(3).map((l) => l.tiles.length).toSet(), {
      2,
      3,
    });
  });

  test('a border is the same width at the edges and between tiles', () {
    const size = Size(100, 100);
    final left = collageTileRect(const Rect.fromLTRB(0, 0, .5, 1), size, 10);
    final right = collageTileRect(const Rect.fromLTRB(.5, 0, 1, 1), size, 10);
    expect(left, const Rect.fromLTRB(10, 10, 45, 90));
    expect(right.left - left.right, 10);
    expect(100 - right.right, 10);
  });

  test('the cover crop has the tile shape and stays inside the photo', () {
    // A 4:3 photo in a square tile shows its middle three quarters.
    expect(
      CollageCrop.cover.toRect(4 / 3, 1),
      const Rect.fromLTRB(.125, 0, .875, 1),
    );
    const zoomed = CollageCrop(zoom: 2, center: Offset(0, 0));
    expect(zoomed.toRect(1, 1), const Rect.fromLTRB(0, 0, .5, .5));
  });

  test('a pan moves the other way across the photo, and a pinch zooms', () {
    const tile = Size(100, 100);
    final panned = const CollageCrop(
      zoom: 2,
    ).moved(photoAspect: 1, tileSize: tile, delta: const Offset(50, 0));
    // Half a tile right, at a half-photo crop, shows a quarter photo more
    // of the left.
    expect(panned.center.dx, closeTo(.25, 1e-9));
    final zoomed = CollageCrop.cover.moved(
      photoAspect: 1,
      tileSize: tile,
      scale: 3,
    );
    expect(zoomed.zoom, 3);
    final out = CollageCrop.cover.moved(
      photoAspect: 1,
      tileSize: tile,
      scale: .5,
    );
    expect(out.zoom, 1);
  });

  test('a collage is saved at 4096 on its long side', () {
    expect(collagePixelSize(CollageAspect.wide), const Size(4096, 2304));
    expect(collagePixelSize(CollageAspect.portrait), const Size(3277, 4096));
  });
}
