import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// Scrolls a list while something is dragged near its top or bottom, so what
/// is out of sight can be dropped on too.
///
/// It follows the pointer anywhere on screen while [isActive], and scrolls
/// faster the closer it is to the edge. The scroll view [builder] returns has
/// to use the controller it is handed.
class DragEdgeScroll extends StatefulWidget {
  /// Creates a scroller around what [builder] returns.
  const DragEdgeScroll({
    required this.isActive,
    required this.builder,
    super.key,
  });

  /// How far from the edge scrolling starts.
  static const double edge = 48;

  /// The most it scrolls in one [tick], at the very edge.
  static const double maxStep = 12;

  /// How often it scrolls.
  static const Duration tick = Duration(milliseconds: 16);

  /// Whether something is being dragged.
  final bool isActive;

  /// Builds the scroll view.
  final Widget Function(BuildContext context, ScrollController controller)
  builder;

  @override
  State<DragEdgeScroll> createState() => _DragEdgeScrollState();
}

class _DragEdgeScrollState extends State<DragEdgeScroll> {
  final _controller = ScrollController();
  Timer? _timer;
  Offset _at = Offset.zero;

  @override
  void initState() {
    super.initState();
    if (widget.isActive) _follow();
  }

  @override
  void didUpdateWidget(DragEdgeScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive == widget.isActive) return;
    widget.isActive ? _follow() : _stop();
  }

  @override
  void dispose() {
    if (widget.isActive) _stop();
    _controller.dispose();
    super.dispose();
  }

  void _follow() => GestureBinding.instance.pointerRouter.addGlobalRoute(_move);

  void _stop() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_move);
    _timer?.cancel();
    _timer = null;
  }

  void _move(PointerEvent event) {
    if (event is! PointerMoveEvent) return;
    _at = event.position;
    if (_step() != 0) _timer ??= Timer.periodic(DragEdgeScroll.tick, _scroll);
  }

  void _scroll(Timer timer) {
    final step = _step();
    if (step == 0) {
      timer.cancel();
      _timer = null;
      return;
    }
    final position = _controller.position;
    position.jumpTo(
      (position.pixels + step).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
  }

  double _step() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !_controller.hasClients) return 0;
    final at = box.globalToLocal(_at);
    if (!box.size.contains(at)) return 0;
    final band = math.min(DragEdgeScroll.edge, box.size.height / 4);
    final fromBottom = box.size.height - at.dy;
    if (at.dy < band) return -DragEdgeScroll.maxStep * (1 - at.dy / band);
    if (fromBottom < band) {
      return DragEdgeScroll.maxStep * (1 - fromBottom / band);
    }
    return 0;
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _controller);
}
