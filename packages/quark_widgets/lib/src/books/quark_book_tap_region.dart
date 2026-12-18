import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// Reports a tap in the middle third of [child], the way a reader taps the
/// middle of a page to show or hide the bars around a book.
///
/// It watches raw pointer events rather than joining the gesture arena, so
/// the text under it keeps every gesture of its own: selecting text, a link,
/// scrolling. A press that moves past the touch slop, lasts as long as a long
/// press, or is joined by a second finger is not a tap. A mouse counts only
/// with its primary button.
///
/// The left and right thirds are left alone, for turning pages.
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
  /// Creates a region that reports a tap in the middle third of [child].
  const QuarkBookTapRegion({
    required this.child,
    required this.onCenterTap,
    this.shouldIgnoreTap,
    super.key,
  });

  /// What is drawn, and tapped through.
  final Widget child;

  /// Called after a tap lands in the middle third; null reports nothing.
  final VoidCallback? onCenterTap;

  /// Optional predicate checked with the global tap position before calling
  /// [onCenterTap]; returning true leaves the tap to an inner control (such as
  /// tapping a highlight).
  final bool Function(Offset globalPosition)? shouldIgnoreTap;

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
    final onCenterTap = widget.onCenterTap;
    final box = context.findRenderObject();
    if (onCenterTap == null || box is! RenderBox || !box.hasSize) return;
    if ((event.localPosition - _down).distance > kTouchSlop) return;
    if (widget.shouldIgnoreTap?.call(event.position) ?? false) return;
    final third = box.size.width / 3;
    final x = event.localPosition.dx;
    if (x < third || x > third * 2) return;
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
