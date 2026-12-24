import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// Reports a tap in the middle of [child], between the two side areas each
/// [edgeFraction] of its width (a third by default), the way a reader taps the
/// middle of a page to show or hide the bars around a book. When [onTap] is
/// supplied, a tap anywhere in [child] calls [onTap] instead (for example to
/// pause and resume hands-free reading, #4915).
///
/// It watches raw pointer events rather than joining the gesture arena, so
/// the text under it keeps every gesture of its own: selecting text, a link,
/// scrolling. A press that moves past the touch slop, lasts as long as a long
/// press, or is joined by a second finger is not a tap. A mouse counts only
/// with its primary button.
///
/// The side areas are left alone when [onTap] is null, for turning pages;
/// pass the same [edgeFraction] the book view turns pages with.
///
/// Key prefixes: none; it draws nothing of its own.
///
/// ```dart
/// QuarkBookTapRegion(
///   onCenterTap: () => setState(() => barsVisible = !barsVisible),
///   child: QuarkBookView(...),
/// );
/// ```
class QuarkBookTapRegion extends StatefulWidget {
  /// Creates a region that reports a tap in the middle third of [child], or
  /// anywhere in [child] when [onTap] is provided.
  const QuarkBookTapRegion({
    required this.child,
    required this.onCenterTap,
    this.shouldIgnoreTap,
    this.onTap,
    this.onTapAt,
    this.edgeFraction = defaultEdgeFraction,
    super.key,
  }) : assert(edgeFraction > 0 && edgeFraction < 0.5);

  /// The share of the width each side area takes unless told otherwise.
  static const double defaultEdgeFraction = 1 / 3;

  /// What is drawn, and tapped through.
  final Widget child;

  /// Called after a tap lands in the middle when [onTap] is null; null
  /// reports nothing.
  final VoidCallback? onCenterTap;

  /// Optional predicate checked with the global tap position before calling
  /// [onCenterTap]; returning true leaves the tap to an inner control (such as
  /// tapping a highlight).
  final bool Function(Offset globalPosition)? shouldIgnoreTap;

  /// Called after a tap lands anywhere in [child]; takes precedence over
  /// [onCenterTap] while non-null.
  final VoidCallback? onTap;

  /// Called with the global tap position after a tap lands anywhere in [child];
  /// takes precedence over [onCenterTap] when [onTap] is null.
  final ValueChanged<Offset>? onTapAt;

  /// The share of the width each side area takes, between 0 and one half; the
  /// middle is what is left.
  final double edgeFraction;

  /// Marks [child] so a tap on it (such as a picture or a button inside the
  /// page) does not also trigger [onCenterTap].
  static Widget ignore({required Widget child}) =>
      MetaData(metaData: _ignoreCenterTap, child: child);

  static const Object _ignoreCenterTap = Object();

  @override
  State<QuarkBookTapRegion> createState() => _QuarkBookTapRegionState();
}

class _QuarkBookTapRegionState extends State<QuarkBookTapRegion> {
  int? _pointer;
  Offset _down = Offset.zero;
  Timer? _longPress;

  @override
  void dispose() {
    _longPress?.cancel();
    super.dispose();
  }

  void _cancel() {
    _pointer = null;
    _longPress?.cancel();
  }

  void _onDown(PointerDownEvent event) {
    final primary =
        event.kind != PointerDeviceKind.mouse ||
        event.buttons == kPrimaryMouseButton;
    // A second finger makes it a pinch or a two-finger gesture, not a tap.
    _pointer = _pointer == null && primary ? event.pointer : -1;
    _down = event.localPosition;
    _longPress?.cancel();
    // Held as long as a long press, it is one, whenever it lifts.
    _longPress = Timer(kLongPressTimeout, () => _pointer = -1);
  }

  void _onUp(PointerUpEvent event) {
    final pointer = _pointer;
    _cancel();
    if (pointer != event.pointer) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    if ((event.localPosition - _down).distance > kTouchSlop) return;
    if (widget.shouldIgnoreTap?.call(event.position) ?? false) return;
    final onTap = widget.onTap;
    if (onTap != null) {
      onTap();
      return;
    }
    final onTapAt = widget.onTapAt;
    if (onTapAt != null) {
      if (_hitsInteractive(box, event.localPosition)) return;
      onTapAt(event.position);
      return;
    }
    final onCenterTap = widget.onCenterTap;
    if (onCenterTap == null) return;
    final edge = box.size.width * widget.edgeFraction;
    final x = event.localPosition.dx;
    if (x < edge || x > box.size.width - edge) return;
    if (_hitsInteractive(box, event.localPosition)) return;
    onCenterTap();
  }

  /// Whether a link or a widget wrapped with [QuarkBookTapRegion.ignore] lies
  /// under [position], so tapping it does not also hide or show the bars.
  bool _hitsInteractive(RenderBox box, Offset position) {
    final result = BoxHitTestResult();
    box.hitTest(result, position: position);
    for (final entry in result.path) {
      final target = entry.target;
      if (target is RenderMetaData &&
          identical(target.metaData, QuarkBookTapRegion._ignoreCenterTap)) {
        return true;
      }
      if (target is RenderSemanticsAnnotations &&
          target.properties.link == true) {
        return true;
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: _onDown,
    onPointerUp: _onUp,
    onPointerCancel: (_) => _cancel(),
    child: widget.child,
  );
}
