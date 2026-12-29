import 'package:material_ui/material_ui.dart';

import '../../core/quark_avatar.dart';
import '../../models/chat_room_person_item.dart';
import '../../theme/quark_tokens.dart';
import '../../theme/reduce_motion.dart';

/// A person's picture in a voice room, with a ring around it while they talk
/// (#5938).
///
/// The ring takes its space whether or not it is drawn, so nothing moves when
/// someone starts talking. It fades in and out while they talk, and holds
/// still under reduced motion. It is silent to a screen reader: the widget
/// around it says who is talking.
///
/// Key prefixes: `room_ring_<id>` on the ring, while it is drawn.
///
/// ```dart
/// RoomAvatar(person: person, size: 28);
/// ```
class RoomAvatar extends StatefulWidget {
  /// Draws [person] in a circle [size] wide, ring included.
  const RoomAvatar({
    required this.person,
    required this.size,
    this.avatarBuilder,
    super.key,
  });

  /// Whose picture it is, and whether they are talking.
  final ChatRoomPersonItem person;

  /// The diameter, ring included.
  final double size;

  /// Builds a person's picture from their id at a diameter; null draws their
  /// initials.
  final Widget Function(BuildContext context, String id, double size)?
  avatarBuilder;

  /// The ring's width.
  static const double ringWidth = 2;

  @override
  State<RoomAvatar> createState() => _RoomAvatarState();
}

class _RoomAvatarState extends State<RoomAvatar>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
    value: 1,
    lowerBound: 0.4,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateMotion();
  }

  @override
  void didUpdateWidget(RoomAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateMotion();
  }

  @override
  void didChangeAccessibilityFeatures() => _updateMotion();

  void _updateMotion() {
    final pulses = widget.person.isTalking && !reduceMotionOf(context);
    if (pulses == _pulse.isAnimating) return;
    if (pulses) {
      _pulse.repeat(reverse: true);
    } else {
      _pulse.value = 1;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final person = widget.person;
    final avatarBuilder = widget.avatarBuilder;
    // A gap as wide as the ring keeps it apart from the picture.
    const inset = RoomAvatar.ringWidth * 2;
    final diameter = widget.size - inset * 2;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: widget.size,
        child: DecoratedBox(
          // The surface behind the picture keeps overlapping ones apart.
          decoration: BoxDecoration(color: tokens.card, shape: BoxShape.circle),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (person.isTalking)
                FadeTransition(
                  key: ValueKey('room_ring_${person.id}'),
                  opacity: _pulse,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: tokens.success,
                        width: RoomAvatar.ringWidth,
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.all(inset),
                // The initials stand in for a picture, so they keep its size.
                child: MediaQuery.withNoTextScaling(
                  child: QuarkAvatar(
                    id: person.id,
                    name: person.name,
                    size: diameter,
                    imageBuilder: avatarBuilder == null
                        ? null
                        : (context, size) =>
                              avatarBuilder(context, person.id, size),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
