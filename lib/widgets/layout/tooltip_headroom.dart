import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Takes [height] less room than its child, which reaches that far up over
/// what is above it.
///
/// A bar outside the router needs an overlay of its own for its tooltips, and
/// a tooltip only looks for room inside its overlay. This lets the overlay be
/// taller than the bar. The part above takes no taps.
class TooltipHeadroom extends SingleChildRenderObjectWidget {
  /// Creates headroom of [height] over [child]'s bottom part.
  const TooltipHeadroom({
    required this.height,
    required Widget super.child,
    super.key,
  });

  /// How far the child reaches up. The child must be at least this tall.
  final double height;

  @override
  RenderTooltipHeadroom createRenderObject(BuildContext context) =>
      RenderTooltipHeadroom(height);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderTooltipHeadroom renderObject,
  ) => renderObject.headroom = height;
}

/// Lays out a [TooltipHeadroom].
class RenderTooltipHeadroom extends RenderShiftedBox {
  /// Creates the render object.
  RenderTooltipHeadroom(this._headroom) : super(null);

  double _headroom;

  /// See [TooltipHeadroom.height].
  set headroom(double value) {
    if (value == _headroom) return;
    _headroom = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child!
      ..layout(
        constraints.copyWith(
          minHeight: constraints.minHeight + _headroom,
          maxHeight: constraints.maxHeight + _headroom,
        ),
        parentUsesSize: true,
      );
    (child.parentData! as BoxParentData).offset = Offset(0, -_headroom);
    size = Size(child.size.width, child.size.height - _headroom);
  }
}
