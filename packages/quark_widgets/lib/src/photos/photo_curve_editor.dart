import 'package:material_ui/material_ui.dart';

import '../models/photo_tone_channels.dart';
import '../theme/quark_tokens.dart';
import 'photo_curve_editor/photo_curve_handle.dart';
import 'photo_curve_editor/photo_curve_painter.dart';

/// A point curve a person shapes (#4536): the [PhotoCurve] drawn on a square
/// from black, bottom left, to white, top right, with a handle on each
/// point. The square holds the curve's area and, around it, a margin of
/// half a handle.
///
/// Tap the square to place a point (up to [PhotoCurve.maxPoints]), drag a
/// handle to move its point between its neighbors, and double-tap an interior
/// one to remove it; the two ends cannot be removed. Every change goes out
/// through [onChanged] as the whole new curve; the caller owns the curve. The
/// line is the monotone cubic the Quark renders with, so it is the curve the
/// photo goes through.
///
/// Key prefixes: `photo_curve_editor` on the square and
/// `photo_curve_point_<index>` on each handle, from 0 at the left.
///
/// ```dart
/// PhotoCurveEditor(
///   curve: adjustments.curve(PhotoChannel.rgb),
///   onChanged: (curve) => controller.setCurve(PhotoChannel.rgb, curve),
///   onChangeEnd: controller.endAdjusting,
/// );
/// ```
class PhotoCurveEditor extends StatelessWidget {
  /// Creates the editor for [curve].
  const PhotoCurveEditor({
    required this.curve,
    required this.onChanged,
    this.onChangeEnd,
    super.key,
  });

  /// The curve as it stands.
  final PhotoCurve curve;

  /// Called with the whole curve after a point is placed, moved or removed.
  final ValueChanged<PhotoCurve> onChanged;

  /// Called as a handle is let go and after a point is placed or removed,
  /// which closes one change into one step of the editor's history. Null
  /// when the caller does not care.
  final VoidCallback? onChangeEnd;

  /// The side of the square at most.
  static const maxSide = 320.0;

  /// The margin between the square's edge and the curve's area: half a
  /// handle, so a handle on the area's edge is whole and takes touches all
  /// round.
  static const margin = PhotoCurveHandle.hitSize / 2;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxSide),
        child: AspectRatio(
          aspectRatio: 1,
          child: LayoutBuilder(
            builder: (context, constraints) {
              const inset = margin;
              final side = constraints.biggest.shortestSide - 2 * inset;
              Offset toCurve(Offset local) => Offset(
                (local.dx - inset) / side,
                1 - (local.dy - inset) / side,
              );
              Offset toLocal(Offset point) => Offset(
                inset + point.dx * side,
                inset + (1 - point.dy) * side,
              );
              return Stack(
                children: [
                  Positioned.fill(
                    child: Semantics(
                      label: 'Tone curve',
                      child: GestureDetector(
                        key: const ValueKey('photo_curve_editor'),
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (details) {
                          final placed = curve.withPoint(
                            toCurve(details.localPosition),
                          );
                          if (placed == curve) return;
                          onChanged(placed);
                          onChangeEnd?.call();
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(inset),
                          child: CustomPaint(
                            size: Size.infinite,
                            painter: PhotoCurvePainter(
                              curve: curve,
                              line: tokens.primary,
                              grid: tokens.border,
                              background: tokens.input,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  for (final (i, point) in curve.points.indexed)
                    Positioned(
                      left: toLocal(point).dx - inset,
                      top: toLocal(point).dy - inset,
                      child: PhotoCurveHandle(
                        key: ValueKey('photo_curve_point_$i'),
                        onDrag: (global) {
                          final box = context.findRenderObject()! as RenderBox;
                          onChanged(
                            curve.withPointMoved(
                              i,
                              toCurve(box.globalToLocal(global)),
                            ),
                          );
                        },
                        onDragEnd: onChangeEnd,
                        onRemove: i > 0 && i < curve.points.length - 1
                            ? () {
                                onChanged(curve.withoutPoint(i));
                                onChangeEnd?.call();
                              }
                            : null,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
