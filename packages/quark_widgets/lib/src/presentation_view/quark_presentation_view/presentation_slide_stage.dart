import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// The main stage drawing the active slide fitted to its box, supporting
/// horizontal swipe gestures to step between slides on touch screens.
class PresentationSlideStage extends StatefulWidget {
  /// Creates a stage displaying [child] at [aspectRatio].
  const PresentationSlideStage({
    required this.aspectRatio,
    required this.label,
    required this.child,
    this.onPrevious,
    this.onNext,
    super.key,
  });

  /// Width divided by height of the slide.
  final double aspectRatio;

  /// Screen reader label for the slide, such as "Slide 2 of 5".
  final String label;

  /// The rendered slide content.
  final Widget child;

  /// Called on a rightward swipe; null at the first slide.
  final VoidCallback? onPrevious;

  /// Called on a leftward swipe; null at the last slide.
  final VoidCallback? onNext;

  /// Horizontal drag distance that triggers a slide change.
  static const double swipeDistance = 48;

  /// Horizontal fling velocity (px/s) that triggers a slide change.
  static const double swipeVelocity = 300;

  @override
  State<PresentationSlideStage> createState() => _PresentationSlideStageState();
}

class _PresentationSlideStageState extends State<PresentationSlideStage> {
  double _startX = 0;

  void _onDragEnd(DragEndDetails details) {
    final traveled = details.globalPosition.dx - _startX;
    final velocity = details.primaryVelocity ?? 0;
    final delta = traveled.abs() >= PresentationSlideStage.swipeDistance
        ? traveled
        : (velocity.abs() > PresentationSlideStage.swipeVelocity
              ? velocity
              : 0);
    if (delta > 0) widget.onPrevious?.call();
    if (delta < 0) widget.onNext?.call();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Semantics(
      container: true,
      label: widget.label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onHorizontalDragStart: (details) => _startX = details.globalPosition.dx,
        onHorizontalDragEnd: _onDragEnd,
        child: ColoredBox(
          key: const ValueKey('presentation_stage'),
          color: tokens.background,
          child: Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Center(
              child: AspectRatio(
                aspectRatio: widget.aspectRatio,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(color: tokens.border),
                  ),
                  child: widget.child,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
