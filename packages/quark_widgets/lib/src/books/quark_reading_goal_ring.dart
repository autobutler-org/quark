import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';
import '../theme/reduce_motion.dart';
import 'quark_reading_goal_ring/goal_ring_painter.dart';

/// A circular progress ring showing how much of a daily reading goal the
/// reader has met today ([completedMinutes] of [goalMinutes]) (#4919).
///
/// The track is drawn in `QuarkTokens.border` and the filled arc in
/// `QuarkTokens.primary`, shifting to `QuarkTokens.success` once the goal is
/// reached. When progress changes, the arc animates smoothly to the new fill.
/// Under reduced motion — when `reduceMotionOf` is true (Android's "Remove
/// animations", the browser's `prefers-reduced-motion`, or iOS Reduce Motion)
/// — the ring snaps directly to its current fill with no sweep animation.
///
/// Key prefixes: `reading_goal_ring` on the ring box and
/// `reading_goal_ring_value` on the center readout.
///
/// ```dart
/// const QuarkReadingGoalRing(
///   completedMinutes: 18,
///   goalMinutes: 30,
/// );
/// ```
class QuarkReadingGoalRing extends StatefulWidget {
  /// Creates a goal ring for [completedMinutes] read toward [goalMinutes].
  const QuarkReadingGoalRing({
    required this.completedMinutes,
    required this.goalMinutes,
    this.size = 96,
    this.strokeWidth = 8,
    super.key,
  });

  /// Minutes read today. Values below zero are treated as zero.
  final int completedMinutes;

  /// Target minutes for the day. Must be positive to compute progress.
  final int goalMinutes;

  /// Width and height of the ring in logical pixels. Defaults to 96.
  final double size;

  /// Thickness of the ring stroke in logical pixels. Defaults to 8.
  final double strokeWidth;

  @override
  State<QuarkReadingGoalRing> createState() => _QuarkReadingGoalRingState();
}

class _QuarkReadingGoalRingState extends State<QuarkReadingGoalRing>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _fillDuration = Duration(milliseconds: 450);

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _fillDuration,
  );
  bool _initialized = false;
  bool _reduceMotion = false;

  int get _completed => math.max(0, widget.completedMinutes);

  double get _targetProgress => widget.goalMinutes <= 0
      ? 0.0
      : (_completed / widget.goalMinutes).clamp(0.0, 1.0);

  bool get _isComplete =>
      widget.goalMinutes > 0 && _completed >= widget.goalMinutes;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = reduceMotionOf(context);
    if (!_initialized) {
      _initialized = true;
      _reduceMotion = reduce;
      _moveToTarget();
      return;
    }
    if (reduce != _reduceMotion) {
      _reduceMotion = reduce;
      if (reduce) {
        _controller.value = _targetProgress;
      }
    }
  }

  @override
  void didUpdateWidget(QuarkReadingGoalRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.completedMinutes != widget.completedMinutes ||
        oldWidget.goalMinutes != widget.goalMinutes) {
      _moveToTarget();
    }
  }

  @override
  void didChangeAccessibilityFeatures() {
    setState(() {
      _reduceMotion = reduceMotionOf(context);
      if (_reduceMotion) {
        _controller.value = _targetProgress;
      }
    });
  }

  void _moveToTarget() {
    final target = _targetProgress;
    if (_reduceMotion || _controller.value == target) {
      _controller.value = target;
      return;
    }
    _controller.animateTo(
      target,
      duration: _fillDuration,
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final fillColor = _isComplete ? tokens.success : tokens.primary;
    final completed = _completed;
    final goal = math.max(0, widget.goalMinutes);
    final percent = (_targetProgress * 100).round();
    final semanticLabel = _isComplete
        ? '$completed of $goal minutes read today, daily goal reached'
        : '$completed of $goal minutes read today';

    return Semantics(
      label: semanticLabel,
      value: '$percent%',
      excludeSemantics: true,
      child: SizedBox.square(
        key: const ValueKey('reading_goal_ring'),
        dimension: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, child) => CustomPaint(
            painter: GoalRingPainter(
              progress: _controller.value,
              fillColor: fillColor,
              trackColor: tokens.border,
              strokeWidth: widget.strokeWidth,
            ),
            child: child,
          ),
          child: Padding(
            padding: EdgeInsets.all(widget.strokeWidth + tokens.spacingXs),
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  key: const ValueKey('reading_goal_ring_value'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '$completed',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        color: tokens.cardForeground,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      'of $goal min',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: tokens.secondaryForeground,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
