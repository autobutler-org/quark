import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/photo_geometry.dart';
import '../theme/quark_tokens.dart';
import 'photo_geometry_canvas/photo_geometry_corner_handle.dart';
import 'photo_geometry_canvas/photo_geometry_painter.dart';

/// The photo in the geometry editor (#4206): a decoded preview the caller
/// fetched, fitted inside the space it is given. The Quark draws the preview
/// with the mapping it saves with, so this widget does no geometry of its
/// own.
///
/// With [editingCorners] the caller hands in the photo with only its lens
/// corrections, the one the corners are placed on, and the canvas draws four
/// handles on [PhotoGeometry.perspectiveQuad] to drag onto lines that should
/// come out straight. A drag that would cross the shape over is not
/// reported, so [onCornersChanged] only ever hears corners the Quark
/// accepts.
///
/// [image] is null until the first preview arrives, which shows a
/// [QuarkLoader], or [error] when it could not be drawn. While a newer
/// preview is on its way, [isUpdating] keeps the last one showing with a
/// small [QuarkLoader] in its corner; an [error] over a preview that did
/// draw shows beneath it.
///
/// Key prefixes: `photo_geometry_canvas`, `photo_geometry_canvas_updating`,
/// `photo_geometry_canvas_error`, and `photo_geometry_corner_<i>` for the
/// corners, 0 to 3 from the top-left, clockwise.
///
/// ```dart
/// PhotoGeometryCanvas(
///   image: controller.image,
///   isUpdating: controller.isPreviewing,
///   geometry: controller.geometry,
///   editingCorners: controller.isPlacingCorners,
///   onCornersChanged: controller.setCorners,
/// );
/// ```
class PhotoGeometryCanvas extends StatelessWidget {
  /// Creates the canvas.
  const PhotoGeometryCanvas({
    required this.image,
    required this.geometry,
    required this.editingCorners,
    required this.onCornersChanged,
    this.isUpdating = false,
    this.error,
    super.key,
  });

  /// The space kept around the photo, so a corner handle on its edge can be
  /// grabbed whole.
  static const padding = 24.0;

  /// The preview, decoded, or null until the first one arrives.
  final ui.Image? image;

  /// Whether a newer preview is being drawn.
  final bool isUpdating;

  /// What went wrong drawing the preview, worded for the person, or null.
  final String? error;

  /// The edit, whose corners the handles show.
  final PhotoGeometry geometry;

  /// Whether the corners are being placed on [image].
  final bool editingCorners;

  /// Called with the four corners, in fractions of the photo, as one is
  /// dragged.
  final ValueChanged<List<Offset>> onCornersChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final image = this.image;
    final error = this.error;
    final errorText = error == null
        ? null
        : Text(
            error,
            key: const ValueKey('photo_geometry_canvas_error'),
            textAlign: TextAlign.center,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          );
    if (image == null) {
      return Center(
        key: const ValueKey('photo_geometry_canvas'),
        child: Padding(
          padding: const EdgeInsets.all(padding),
          child: errorText ?? const QuarkLoader(size: 32),
        ),
      );
    }
    final imageSize = Size(image.width.toDouble(), image.height.toDouble());
    final quad = geometry.perspectiveQuad;
    return Column(
      key: const ValueKey('photo_geometry_canvas'),
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final room = Size(
                (constraints.maxWidth - 2 * padding).clamp(1, double.infinity),
                (constraints.maxHeight - 2 * padding).clamp(1, double.infinity),
              );
              final fitted = applyBoxFit(
                BoxFit.contain,
                imageSize,
                room,
              ).destination;
              final rect = Alignment.center.inscribe(
                fitted,
                const Offset(padding, padding) & room,
              );
              Offset place(Offset c) =>
                  rect.topLeft + Offset(c.dx * rect.width, c.dy * rect.height);
              return Stack(
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: PhotoGeometryPainter(
                        image: image,
                        rect: rect,
                        lineColor: tokens.primary,
                        quad: editingCorners ? quad : null,
                      ),
                    ),
                  ),
                  if (editingCorners)
                    for (var i = 0; i < 4; i++)
                      PhotoGeometryCornerHandle(
                        key: ValueKey('photo_geometry_corner_$i'),
                        center: place(quad[i]),
                        onDrag: (delta) {
                          final moved =
                              quad[i] +
                              Offset(
                                delta.dx / rect.width,
                                delta.dy / rect.height,
                              );
                          final next = List<Offset>.of(quad)
                            ..[i] = Offset(
                              moved.dx.clamp(0.0, 1.0),
                              moved.dy.clamp(0.0, 1.0),
                            );
                          if (PhotoGeometry.isValidQuad(next)) {
                            onCornersChanged(next);
                          }
                        },
                      ),
                  if (isUpdating)
                    Positioned(
                      top: tokens.spacingSm,
                      right: tokens.spacingSm,
                      child: const QuarkLoader(
                        key: ValueKey('photo_geometry_canvas_updating'),
                        size: 20,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        if (errorText != null)
          Padding(padding: EdgeInsets.all(tokens.spacingSm), child: errorText),
      ],
    );
  }
}
