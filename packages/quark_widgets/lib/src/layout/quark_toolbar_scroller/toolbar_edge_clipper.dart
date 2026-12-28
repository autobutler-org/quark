import 'package:material_ui/material_ui.dart';

/// Cuts [left] and [right] off the sides of a scrolling toolbar, so its
/// controls end before a chevron instead of showing through behind it.
///
/// A clip rather than padding: the toolbar keeps its width as a chevron comes
/// and goes, so its controls do not jump under a drag.
class ToolbarEdgeClipper extends CustomClipper<Rect> {
  /// Creates a clipper that hides [left] and [right] logical pixels.
  const ToolbarEdgeClipper({required this.left, required this.right});

  /// The width hidden at the left edge.
  final double left;

  /// The width hidden at the right edge.
  final double right;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(left, 0, size.width - right, size.height);

  @override
  bool shouldReclip(ToolbarEdgeClipper oldClipper) =>
      left != oldClipper.left || right != oldClipper.right;
}
