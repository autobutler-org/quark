import 'package:material_ui/material_ui.dart';

/// One of a `TrimBar`'s two handles with its timestamp above it: a layer the
/// size of the bar holding the label and the circle, each positioned on its
/// own.
///
/// The label and the circle are positioned separately on purpose. Nesting
/// them in a single Column made the Column — not the circle — the thing
/// being positioned, so the circle inherited the label's width and height
/// and drifted right and down off the track.
///
/// The circle answers drags across a full Material touch target, larger than
/// it is drawn, and reports each drag's horizontal movement through
/// [onDragDelta]. [handleKey] goes on that touch target.
class TrimBarHandle extends StatelessWidget {
  /// Creates the handle centered at [centerX], [centerY] in a bar [width]
  /// wide.
  const TrimBarHandle({
    super.key,
    required this.handleKey,
    required this.centerX,
    required this.centerY,
    required this.width,
    required this.labelSize,
    required this.labelStyle,
    required this.label,
    required this.color,
    required this.ring,
    required this.onDragDelta,
  });

  /// The diameter of the circle drawn.
  static const double size = 24.0;

  /// The side of the square that answers touches.
  static const double touchSize = kMinInteractiveDimension;

  /// The key on the touch target, which a test or a `.probe` script drags.
  final Key handleKey;

  /// Where the handle's center sits across the bar.
  final double centerX;

  /// Where the track's center line sits down the bar.
  final double centerY;

  /// How wide the bar is.
  final double width;

  /// The slot the label sits in, the same for both handles.
  final Size labelSize;

  /// The label's text style.
  final TextStyle labelStyle;

  /// The timestamp shown above the handle.
  final String label;

  /// The circle's fill.
  final Color color;

  /// The ring around the circle, which sets it off from what is behind it.
  final Color ring;

  /// Called with each drag's horizontal movement, in logical pixels.
  final ValueChanged<double> onDragDelta;

  @override
  Widget build(BuildContext context) {
    // Slot widths can exceed the bar on very narrow layouts; keep the clamp
    // bounds ordered so they stay valid.
    final labelLeftMax = (width - labelSize.width).clamp(0.0, double.infinity);
    final handleLeftMax = (width - size).clamp(0.0, double.infinity);
    final handleLeft = (centerX - size / 2).clamp(0.0, handleLeftMax);

    return Positioned.fill(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            top: 0,
            left: (centerX - labelSize.width / 2).clamp(0.0, labelLeftMax),
            width: labelSize.width,
            height: labelSize.height,
            child: Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 1,
              style: labelStyle,
            ),
          ),
          Positioned(
            top: centerY - touchSize / 2,
            left: handleLeft - (touchSize - size) / 2,
            child: GestureDetector(
              key: handleKey,
              behavior: HitTestBehavior.opaque,
              onHorizontalDragUpdate: (details) =>
                  onDragDelta(details.delta.dx),
              child: SizedBox.square(
                dimension: touchSize,
                child: Center(
                  child: Container(
                    width: size,
                    height: size,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                      border: Border.all(color: ring, width: 2),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
