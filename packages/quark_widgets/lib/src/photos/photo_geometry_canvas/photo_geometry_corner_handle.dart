import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One draggable corner of the photo geometry editor's corners, centered on
/// [center] in its parent's coordinates. It reports each drag movement in
/// pixels through [onDrag].
class PhotoGeometryCornerHandle extends StatelessWidget {
  /// Creates the handle.
  const PhotoGeometryCornerHandle({
    required this.center,
    required this.onDrag,
    super.key,
  });

  /// The width and height of the handle's touch target.
  static const size = 44.0;

  /// Where the corner is.
  final Offset center;

  /// Called with how far the corner was dragged since the last call.
  final ValueChanged<Offset> onDrag;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Positioned(
      left: center.dx - size / 2,
      top: center.dy - size / 2,
      width: size,
      height: size,
      child: MouseRegion(
        cursor: SystemMouseCursors.move,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanUpdate: (details) => onDrag(details.delta),
          child: Center(
            child: Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                color: tokens.primary,
                shape: BoxShape.circle,
                border: Border.all(color: tokens.primaryForeground, width: 2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
