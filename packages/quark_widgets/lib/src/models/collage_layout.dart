import 'dart:math' as math;
import 'dart:ui';

/// The shape of a collage: square, 4:5 portrait, or 16:9 wide (#4190).
enum CollageAspect {
  /// One to one.
  square('square', 'Square', 1),

  /// Four wide by five tall, a portrait post.
  portrait('portrait', '4:5', 4 / 5),

  /// Sixteen wide by nine tall, a screen.
  wide('wide', '16:9', 16 / 9);

  const CollageAspect(this.id, this.label, this.ratio);

  /// A stable name, used in keys: `collage_aspect_<id>`.
  final String id;

  /// What the control reads.
  final String label;

  /// Width over height.
  final double ratio;
}

/// An arrangement of tiles on a collage canvas (#4190).
///
/// Each tile is a rectangle in fractions of the canvas, 0 to 1 on each axis,
/// so the same layout draws the app's preview and the Quark's render at any
/// size. [all] holds every layout, 2, 3, 4, 6 and 9 tiles.
class CollageLayout {
  /// Creates a layout.
  const CollageLayout({
    required this.id,
    required this.label,
    required this.tiles,
  });

  /// A stable name, used in keys: `collage_layout_<id>`.
  final String id;

  /// What the layout's tooltip reads.
  final String label;

  /// The tiles, in the order photos fill them.
  final List<Rect> tiles;

  /// Every layout, fewest tiles first.
  static const List<CollageLayout> all = [
    CollageLayout(
      id: 'two_columns',
      label: 'Two side by side',
      tiles: [Rect.fromLTRB(0, 0, .5, 1), Rect.fromLTRB(.5, 0, 1, 1)],
    ),
    CollageLayout(
      id: 'two_rows',
      label: 'Two stacked',
      tiles: [Rect.fromLTRB(0, 0, 1, .5), Rect.fromLTRB(0, .5, 1, 1)],
    ),
    CollageLayout(
      id: 'three_columns',
      label: 'Three side by side',
      tiles: [
        Rect.fromLTRB(0, 0, 1 / 3, 1),
        Rect.fromLTRB(1 / 3, 0, 2 / 3, 1),
        Rect.fromLTRB(2 / 3, 0, 1, 1),
      ],
    ),
    CollageLayout(
      id: 'three_feature',
      label: 'One large, two small',
      tiles: [
        Rect.fromLTRB(0, 0, .5, 1),
        Rect.fromLTRB(.5, 0, 1, .5),
        Rect.fromLTRB(.5, .5, 1, 1),
      ],
    ),
    CollageLayout(
      id: 'four_grid',
      label: 'Two by two',
      tiles: [
        Rect.fromLTRB(0, 0, .5, .5),
        Rect.fromLTRB(.5, 0, 1, .5),
        Rect.fromLTRB(0, .5, .5, 1),
        Rect.fromLTRB(.5, .5, 1, 1),
      ],
    ),
    CollageLayout(
      id: 'four_feature',
      label: 'One large, three small',
      tiles: [
        Rect.fromLTRB(0, 0, 1, 2 / 3),
        Rect.fromLTRB(0, 2 / 3, 1 / 3, 1),
        Rect.fromLTRB(1 / 3, 2 / 3, 2 / 3, 1),
        Rect.fromLTRB(2 / 3, 2 / 3, 1, 1),
      ],
    ),
    CollageLayout(
      id: 'six_grid',
      label: 'Three by two',
      tiles: [
        Rect.fromLTRB(0, 0, 1 / 3, .5),
        Rect.fromLTRB(1 / 3, 0, 2 / 3, .5),
        Rect.fromLTRB(2 / 3, 0, 1, .5),
        Rect.fromLTRB(0, .5, 1 / 3, 1),
        Rect.fromLTRB(1 / 3, .5, 2 / 3, 1),
        Rect.fromLTRB(2 / 3, .5, 1, 1),
      ],
    ),
    CollageLayout(
      id: 'six_rows',
      label: 'Two by three',
      tiles: [
        Rect.fromLTRB(0, 0, .5, 1 / 3),
        Rect.fromLTRB(.5, 0, 1, 1 / 3),
        Rect.fromLTRB(0, 1 / 3, .5, 2 / 3),
        Rect.fromLTRB(.5, 1 / 3, 1, 2 / 3),
        Rect.fromLTRB(0, 2 / 3, .5, 1),
        Rect.fromLTRB(.5, 2 / 3, 1, 1),
      ],
    ),
    CollageLayout(
      id: 'nine_grid',
      label: 'Three by three',
      tiles: [
        Rect.fromLTRB(0, 0, 1 / 3, 1 / 3),
        Rect.fromLTRB(1 / 3, 0, 2 / 3, 1 / 3),
        Rect.fromLTRB(2 / 3, 0, 1, 1 / 3),
        Rect.fromLTRB(0, 1 / 3, 1 / 3, 2 / 3),
        Rect.fromLTRB(1 / 3, 1 / 3, 2 / 3, 2 / 3),
        Rect.fromLTRB(2 / 3, 1 / 3, 1, 2 / 3),
        Rect.fromLTRB(0, 2 / 3, 1 / 3, 1),
        Rect.fromLTRB(1 / 3, 2 / 3, 2 / 3, 1),
        Rect.fromLTRB(2 / 3, 2 / 3, 1, 1),
      ],
    ),
  ];

  /// The layouts [photoCount] photos can fill, every tile holding one.
  static List<CollageLayout> forPhotos(int photoCount) => [
    for (final layout in all)
      if (layout.tiles.length <= photoCount) layout,
  ];
}

/// Where a tile's pixels land on a canvas of [size] with a border [border]
/// wide around and between the tiles.
///
/// The tile rectangles are laid over the canvas inset by half the border,
/// and each tile is inset by the other half, so the gap is the same at the
/// edges and between tiles. The Quark's render lays tiles out the same way.
Rect collageTileRect(Rect tile, Size size, double border) {
  final half = border / 2;
  final inner = Size(size.width - border, size.height - border);
  return Rect.fromLTRB(
    half + tile.left * inner.width + half,
    half + tile.top * inner.height + half,
    half + tile.right * inner.width - half,
    half + tile.bottom * inner.height - half,
  );
}

/// How a photo sits in its collage tile: how far it is zoomed in, and the
/// point of the photo at the tile's center, in fractions of the photo.
///
/// At [zoom] 1 the photo just covers the tile. [toRect] turns it into the
/// part of the photo the tile shows, which is what the Quark renders.
class CollageCrop {
  /// Creates a crop.
  const CollageCrop({this.zoom = 1, this.center = const Offset(.5, .5)});

  /// The photo at its smallest, centered.
  static const CollageCrop cover = CollageCrop();

  /// The largest zoom.
  static const double maxZoom = 5;

  /// How far in the photo is zoomed, 1 to [maxZoom].
  final double zoom;

  /// The point of the photo at the tile's center, in fractions of the photo.
  final Offset center;

  /// The part of a photo [photoAspect] wide over tall that a tile
  /// [tileAspect] wide over tall shows, in fractions of the photo. The
  /// center is pulled in so the part never runs past the photo's edge.
  Rect toRect(double photoAspect, double tileAspect) {
    final base = photoAspect > tileAspect
        ? Size(tileAspect / photoAspect, 1)
        : Size(1, photoAspect / tileAspect);
    final w = base.width / zoom, h = base.height / zoom;
    final left = (center.dx - w / 2).clamp(0.0, 1 - w);
    final top = (center.dy - h / 2).clamp(0.0, 1 - h);
    return Rect.fromLTWH(left, top, w, h);
  }

  /// This crop moved by [delta] logical pixels in a tile [tileSize], and
  /// zoomed by [scale] — what a pan, a pinch, or a scroll asks for. The
  /// result keeps within the photo.
  CollageCrop moved({
    required double photoAspect,
    required Size tileSize,
    Offset delta = Offset.zero,
    double scale = 1,
  }) {
    final tileAspect = tileSize.width / tileSize.height;
    final nextZoom = (zoom * scale).clamp(1.0, maxZoom);
    final rect = CollageCrop(
      zoom: nextZoom,
      center: center,
    ).toRect(photoAspect, tileAspect);
    // Dragging the photo right shows more of its left.
    final next = Offset(
      rect.center.dx - delta.dx / tileSize.width * rect.width,
      rect.center.dy - delta.dy / tileSize.height * rect.height,
    );
    final clamped = CollageCrop(
      zoom: nextZoom,
      center: next,
    ).toRect(photoAspect, tileAspect);
    return CollageCrop(zoom: nextZoom, center: clamped.center);
  }

  @override
  bool operator ==(Object other) =>
      other is CollageCrop && other.zoom == zoom && other.center == center;

  @override
  int get hashCode => Object.hash(zoom, center);
}

/// The largest side, in pixels, the Quark renders a collage at.
const int collageMaxSide = 4096;

/// The pixel size a collage of [aspect] is saved at: [collageMaxSide] on
/// its long side.
Size collagePixelSize(CollageAspect aspect) => aspect.ratio >= 1
    ? Size(
        collageMaxSide.toDouble(),
        (collageMaxSide / aspect.ratio).roundToDouble(),
      )
    : Size(
        (collageMaxSide * aspect.ratio).roundToDouble(),
        collageMaxSide.toDouble(),
      );

/// The border, in pixels of a canvas [size], for a border [fraction] of
/// the canvas's short side.
double collageBorderPixels(Size size, double fraction) =>
    fraction * math.min(size.width, size.height);
