import 'package:material_ui/material_ui.dart';

import '../../theme/reduce_motion.dart';

/// Slides the hidden sidebar of a `QuarkSplitView` in over its content, and
/// out again.
///
/// Key prefix: `split_view_peek` on the sidebar while it is in.
class SplitViewPeek extends StatelessWidget {
  /// Creates the split view's content, [child], with [sidebar] ready to slide
  /// over it.
  const SplitViewPeek({
    required this.isPeeking,
    required this.width,
    required this.sidebar,
    required this.child,
    super.key,
  });

  /// Whether the sidebar is in.
  final bool isPeeking;

  /// How wide the sidebar is.
  final double width;

  /// What slides in. Built only while it shows.
  final Widget sidebar;

  /// What it slides over.
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      child,
      PositionedDirectional(
        top: 0,
        bottom: 0,
        start: 0,
        child: AnimatedSwitcher(
          duration: reduceMotionOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 180),
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeIn,
          layoutBuilder: (current, previous) => Stack(
            alignment: AlignmentDirectional.topStart,
            children: [...previous, ?current],
          ),
          transitionBuilder: (child, animation) => SlideTransition(
            position: Tween(
              begin: const Offset(-1, 0),
              end: Offset.zero,
            ).animate(animation),
            textDirection: Directionality.of(context),
            child: child,
          ),
          child: isPeeking
              ? SizedBox(
                  key: const ValueKey('split_view_peek'),
                  width: width,
                  height: double.infinity,
                  child: Material(elevation: 8, child: sidebar),
                )
              : const SizedBox.shrink(),
        ),
      ),
    ],
  );
}
