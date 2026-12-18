import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Places a `QuarkBookSelectionMenu` beside [selectionRect] inside the
/// viewport without overflowing or covering the selected text.
///
/// Placement order:
/// 1. Above [selectionRect] by [gap], centered on the selection horizontally.
/// 2. Below [selectionRect] by [handleClearance] + [gap] so it clears the
///    bottom selection handles.
/// 3. Below [selectionRect] by [gap] alone if vertical space is tight.
/// 4. Left or right of [selectionRect] if a tall selection spans nearly the
///    whole height.
/// 5. Clamped inside [margin] on all four edges as a final fallback.
class BookSelectionMenuLayoutDelegate extends SingleChildLayoutDelegate {
  /// Creates a layout delegate anchoring a menu beside [selectionRect].
  const BookSelectionMenuLayoutDelegate({
    required this.selectionRect,
    required this.margin,
    required this.gap,
    required this.handleClearance,
  });

  /// Bounding box of the selected text in the menu container's coordinates.
  final Rect selectionRect;

  /// Minimum inset from every edge of the viewport.
  final double margin;

  /// Clear space between the menu and the selection or handles.
  final double gap;

  /// Extra clearance below [selectionRect] to avoid covering drag handles.
  final double handleClearance;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final maxWidth = math.max(0.0, constraints.maxWidth - margin * 2);
    final maxHeight = math.max(0.0, constraints.maxHeight - margin * 2);
    return BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight);
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxX = math.max(margin, size.width - margin - childSize.width);
    final maxY = math.max(margin, size.height - margin - childSize.height);
    final centeredX = (selectionRect.center.dx - childSize.width / 2).clamp(
      margin,
      maxX,
    );

    // 1. Prefer above the selection.
    final aboveY = selectionRect.top - gap - childSize.height;
    if (aboveY >= margin) {
      return Offset(centeredX, aboveY);
    }

    // 2. Otherwise below the selection and its handles.
    final belowWithHandlesY = selectionRect.bottom + handleClearance + gap;
    if (belowWithHandlesY + childSize.height <= size.height - margin) {
      return Offset(centeredX, belowWithHandlesY);
    }

    // 3. Below the selection with standard gap if handles squeeze tight.
    final belowTightY = selectionRect.bottom + gap;
    if (belowTightY + childSize.height <= size.height - margin) {
      return Offset(centeredX, belowTightY);
    }

    // 4. Beside the selection horizontally if there is room.
    final centeredY = (selectionRect.center.dy - childSize.height / 2).clamp(
      margin,
      maxY,
    );
    final rightX = selectionRect.right + gap;
    if (rightX + childSize.width <= size.width - margin) {
      return Offset(rightX, centeredY);
    }
    final leftX = selectionRect.left - gap - childSize.width;
    if (leftX >= margin) {
      return Offset(leftX, centeredY);
    }

    // 5. Fallback when the selection covers nearly the whole viewport: put the
    // menu on whichever vertical edge leaves the most breathing room.
    final spaceAbove = selectionRect.top - margin;
    final spaceBelow = (size.height - margin) - selectionRect.bottom;
    return Offset(centeredX, spaceAbove >= spaceBelow ? margin : maxY);
  }

  @override
  bool shouldRelayout(BookSelectionMenuLayoutDelegate oldDelegate) =>
      oldDelegate.selectionRect != selectionRect ||
      oldDelegate.margin != margin ||
      oldDelegate.gap != gap ||
      oldDelegate.handleClearance != handleClearance;
}
