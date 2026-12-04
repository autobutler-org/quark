import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/photo_geometry.dart';
import '../theme/quark_tokens.dart';
import 'photo_geometry_canvas/photo_geometry_corner_handle.dart';
import 'photo_geometry_canvas/photo_geometry_painter.dart';

/// The photo in the geometry editor (#4206), drawn corrected as the person
/// adjusts it: perspective, lens distortion and vignetting, and the clean
/// crop, from the same math the Quark saves with.
///
/// With [editingCorners] it shows the photo with only its lens corrections,
/// the one the corners are placed on, and four handles on
/// [PhotoGeometry.perspectiveQuad] to drag onto lines that should come out
/// straight. A drag that would cross the shape over is not reported, so
/// [onCornersChanged] only ever hears corners the Quark accepts.
///
/// [image] is null while the photo loads, which shows a [QuarkLoader], and
/// [error] replaces the photo with that sentence.
///
/// Key prefixes: `photo_geometry_canvas`, and `photo_geometry_corner_<i>`
/// for the corners, 0 to 3 from the top-left, clockwise.
///
/// ```dart
/// PhotoGeometryCanvas(
///   image: controller.image,
///   error: controller.loadError,
///   geometry: controller.geometry,
///   editingCorners: controller.tool == PhotoGeometryTool.corners,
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
    this.error,
    super.key,
  });

  /// The space kept around the photo, so a corner handle on its edge can be
  /// grabbed whole.
  static const padding = 24.0;

  /// The photo, decoded, or null while it loads.
  final ui.Image? image;

  /// Why the photo cannot be shown, or null.
  final String? error;

  /// The edit to draw.
  final PhotoGeometry geometry;

  /// Whether the corners are being placed.
  final bool editingCorners;

  /// Called with the four corners, in fractions of the photo, as one is
  /// dragged.
  final ValueChanged<List<Offset>> onCornersChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final image = this.image;
    if (error != null) {
      return Center(
        key: const ValueKey('photo_geometry_canvas'),
        child: Padding(
          padding: const EdgeInsets.all(padding),
          child: Text(
            error,
            textAlign: TextAlign.center,
            style: TextStyle(color: tokens.mutedForeground),
          ),
        ),
      );
    }
    if (image == null) {
      return const Center(
        key: ValueKey('photo_geometry_canvas'),
        child: QuarkLoader(),
      );
    }
    final imageSize = Size(image.width.toDouble(), image.height.toDouble());
    final shown = editingCorners ? geometry.lensOnly : geometry;
    final mesh = PhotoGeometryMesh.build(PhotoGeometryMapper(shown, imageSize));
    final quad = geometry.perspectiveQuad;
    return LayoutBuilder(
      key: const ValueKey('photo_geometry_canvas'),
      builder: (context, constraints) {
        final room = Size(
          (constraints.maxWidth - 2 * padding).clamp(1, double.infinity),
          (constraints.maxHeight - 2 * padding).clamp(1, double.infinity),
        );
        final fitted = applyBoxFit(BoxFit.contain, imageSize, room).destination;
        final rect = Alignment.center.inscribe(
          fitted,
          Offset(padding, padding) & room,
        );
        Offset place(Offset c) =>
            rect.topLeft + Offset(c.dx * rect.width, c.dy * rect.height);
        return Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: PhotoGeometryPainter(
                  image: image,
                  mesh: mesh,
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
                        Offset(delta.dx / rect.width, delta.dy / rect.height);
                    final next = List<Offset>.of(quad)
                      ..[i] = Offset(
                        moved.dx.clamp(0.0, 1.0),
                        moved.dy.clamp(0.0, 1.0),
                      );
                    if (PhotoGeometry.isValidQuad(next)) onCornersChanged(next);
                  },
                ),
          ],
        );
      },
    );
  }
}
