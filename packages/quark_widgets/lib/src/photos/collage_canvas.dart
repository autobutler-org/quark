import 'package:material_ui/material_ui.dart';

import '../models/collage_layout.dart';
import 'collage_canvas/collage_tile_view.dart';

/// The preview of a collage: photos in a [CollageLayout]'s tiles, with a
/// border around and between them, at the collage's shape (#4190).
///
/// A tile's photo pans with a drag and zooms with a pinch or a scroll
/// wheel, reported through [onCropChanged]; a long press picks a tile up,
/// and dropping it on another reports [onSwap]. Which photo is in which
/// tile, and every crop, are the caller's: the canvas only draws them.
///
/// The photos come from [imageBuilder], the whole photo uncropped (an
/// `Image` with `BoxFit.fill`); the canvas sizes and clips it to its crop.
/// The tiles are laid out by [collageTileRect], the same arithmetic the
/// Quark renders with, so the saved collage matches the preview.
///
/// Key prefixes: `collage_tile_<index>` on each tile.
///
/// ```dart
/// CollageCanvas(
///   aspect: CollageAspect.square.ratio,
///   layout: CollageLayout.all.first,
///   photoAspects: controller.photoAspects,
///   crops: controller.crops,
///   borderFraction: .02,
///   borderColor: Colors.white,
///   imageBuilder: (context, index) => Image.memory(bytes[index], fit: BoxFit.fill),
///   onCropChanged: controller.setCrop,
///   onSwap: controller.swap,
/// );
/// ```
class CollageCanvas extends StatelessWidget {
  /// Creates the canvas.
  const CollageCanvas({
    required this.aspect,
    required this.layout,
    required this.photoAspects,
    required this.crops,
    required this.borderFraction,
    required this.borderColor,
    required this.imageBuilder,
    required this.onCropChanged,
    required this.onSwap,
    super.key,
  });

  /// The collage's width over its height.
  final double aspect;

  /// Where the tiles go. Tile `i` shows photo `i`.
  final CollageLayout layout;

  /// Each tile's photo's width over height, as the library shows it.
  final List<double> photoAspects;

  /// How each tile's photo sits in it.
  final List<CollageCrop> crops;

  /// The border's width as a fraction of the collage's short side.
  final double borderFraction;

  /// The border's color.
  final Color borderColor;

  /// The whole photo for tile `index`.
  final Widget Function(BuildContext context, int index) imageBuilder;

  /// Called with a tile and the crop a gesture asks for.
  final void Function(int index, CollageCrop crop) onCropChanged;

  /// Called when the photo in tile `from` is dropped on tile `to`.
  final void Function(int from, int to) onSwap;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: AspectRatio(
        aspectRatio: aspect,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = constraints.biggest;
            final border = collageBorderPixels(size, borderFraction);
            return ColoredBox(
              color: borderColor,
              child: Stack(
                children: [
                  for (var i = 0; i < layout.tiles.length; i++)
                    Positioned.fromRect(
                      rect: collageTileRect(layout.tiles[i], size, border),
                      child: CollageTileView(
                        key: ValueKey('collage_tile_$i'),
                        index: i,
                        size: collageTileRect(
                          layout.tiles[i],
                          size,
                          border,
                        ).size,
                        photoAspect: photoAspects[i],
                        crop: crops[i],
                        image: imageBuilder(context, i),
                        onCropChanged: (crop) => onCropChanged(i, crop),
                        onSwap: onSwap,
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
