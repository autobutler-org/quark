import 'package:flutter/widgets.dart';

/// Clamping scroll physics with no fling: a drag stops where the finger
/// lifts, however fast it was moving.
///
/// What a panorama scrolls with under reduced motion, where the slide a
/// fling would add is decorative motion. A minimum fling velocity no finger
/// reaches makes the drag recognizer report zero velocity at its end, so no
/// ballistic simulation ever starts.
class NoFlingScrollPhysics extends ClampingScrollPhysics {
  /// Creates the physics, over [parent] if given.
  const NoFlingScrollPhysics({super.parent});

  @override
  NoFlingScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      NoFlingScrollPhysics(parent: buildParent(ancestor));

  @override
  double get minFlingVelocity => double.infinity;
}
