import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show PointerScrollEvent, PointerSignalEvent;
import 'package:material_ui/material_ui.dart';

import '../../models/collage_layout.dart';

/// One tile of a [CollageCanvas]: the photo, cropped as [crop] says, that a
/// drag pans, a pinch or a scroll zooms, and a long press picks up to drop
/// on another tile.
///
/// It keeps only the crop a gesture started from, because a pinch reports
/// its scale from the start of the gesture. The crop itself is the
/// caller's, changed through [onCropChanged].
class CollageTileView extends StatefulWidget {
  /// Creates the tile at [index].
  const CollageTileView({
    required this.index,
    required this.size,
    required this.photoAspect,
    required this.crop,
    required this.image,
    required this.onCropChanged,
    required this.onSwap,
    super.key,
  });

  /// The tile's place in the layout.
  final int index;

  /// The tile's size in logical pixels.
  final Size size;

  /// The photo's width over its height, as the library shows it.
  final double photoAspect;

  /// How the photo sits in the tile.
  final CollageCrop crop;

  /// The whole photo, uncropped; the tile sizes and clips it.
  final Widget image;

  /// Called with the crop a pan, pinch or scroll asks for.
  final ValueChanged<CollageCrop> onCropChanged;

  /// Called with the tile another tile was dropped on, from and to.
  final void Function(int from, int to) onSwap;

  @override
  State<CollageTileView> createState() => _CollageTileViewState();
}

class _CollageTileViewState extends State<CollageTileView> {
  CollageCrop _start = CollageCrop.cover;
  double _lastScale = 1;

  void _onScroll(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || widget.size.isEmpty) return;
    widget.onCropChanged(
      widget.crop.moved(
        photoAspect: widget.photoAspect,
        tileSize: widget.size,
        scale: math.exp(-event.scrollDelta.dy / 400),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    if (size.isEmpty) return const SizedBox.shrink();
    final rect = widget.crop.toRect(
      widget.photoAspect,
      size.width / size.height,
    );
    final photo = SizedBox.fromSize(
      size: size,
      child: ClipRect(
        child: Stack(
          children: [
            Positioned(
              left: -rect.left * size.width / rect.width,
              top: -rect.top * size.height / rect.height,
              width: size.width / rect.width,
              height: size.height / rect.height,
              child: widget.image,
            ),
          ],
        ),
      ),
    );
    return DragTarget<int>(
      onWillAcceptWithDetails: (details) => details.data != widget.index,
      onAcceptWithDetails: (details) =>
          widget.onSwap(details.data, widget.index),
      builder: (context, candidates, _) => LongPressDraggable<int>(
        data: widget.index,
        feedback: Opacity(opacity: .8, child: photo),
        childWhenDragging: Opacity(opacity: .3, child: photo),
        child: Listener(
          onPointerSignal: _onScroll,
          child: GestureDetector(
            onScaleStart: (_) {
              _start = widget.crop;
              _lastScale = 1;
            },
            onScaleUpdate: (details) {
              if (widget.size.isEmpty ||
                  details.scale <= 0 ||
                  _lastScale <= 0) {
                return;
              }
              final step = details.scale / _lastScale;
              _lastScale = details.scale;
              _start = _start.moved(
                photoAspect: widget.photoAspect,
                tileSize: widget.size,
                delta: details.focalPointDelta,
                scale: step,
              );
              widget.onCropChanged(_start);
            },
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                border: candidates.isEmpty
                    ? null
                    : Border.all(
                        color: Theme.of(context).colorScheme.primary,
                        width: 3,
                      ),
              ),
              child: photo,
            ),
          ),
        ),
      ),
    );
  }
}
