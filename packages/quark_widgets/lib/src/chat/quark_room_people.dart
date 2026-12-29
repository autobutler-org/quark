import 'package:material_ui/material_ui.dart';

import '../models/chat_room_person_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_room_people/room_avatar.dart';

/// Who is in a channel's voice room, as a small row of overlapping profile
/// pictures (#5938): up to [maxShown] of [people], then "+2" for the rest. It
/// goes in the channel's header and on the channel's row in the list.
///
/// Someone talking has a ring around their picture, and is always among the
/// ones shown while there is room. The ring pulses, and holds still under
/// reduced motion. With nobody in the room the widget draws nothing.
///
/// A screen reader hears everyone, counted ones included: "In voice: Ada
/// (talking), Sam". The row is not tappable.
///
/// Key prefixes: `room_person_<id>` on each picture, `room_ring_<id>` on the
/// ring of someone talking, and `room_people_more` on the "+N" count.
///
/// ```dart
/// QuarkRoomPeople(
///   people: controller.peopleIn(channel.id),
///   avatarBuilder: (context, id, size) => AppAvatar(userId: id, size: size),
/// );
/// ```
class QuarkRoomPeople extends StatelessWidget {
  /// Creates the row for [people].
  const QuarkRoomPeople({
    required this.people,
    this.size = 28,
    this.maxShown = 3,
    this.avatarBuilder,
    super.key,
  });

  /// Everyone in the room, in the order to show them.
  final List<ChatRoomPersonItem> people;

  /// Each picture's diameter, ring included.
  final double size;

  /// How many pictures show before the rest become a count.
  final int maxShown;

  /// Builds a person's picture from their id at a diameter; null draws their
  /// initials.
  final Widget Function(BuildContext context, String id, double size)?
  avatarBuilder;

  /// What a screen reader hears for [people].
  static String spoken(List<ChatRoomPersonItem> people) {
    final names = people.map(
      (p) => p.isTalking ? '${p.name} (talking)' : p.name,
    );
    return 'In voice: ${names.join(', ')}';
  }

  @override
  Widget build(BuildContext context) {
    if (people.isEmpty) return const SizedBox.shrink();
    final tokens = QuarkTokens.of(context);
    // Those talking first, then the rest, but drawn in the order given.
    final chosen = [
      ...people.where((p) => p.isTalking),
      ...people.where((p) => !p.isTalking),
    ].take(maxShown).toSet();
    final shown = people.where(chosen.contains).toList();
    final more = people.length - shown.length;
    return Semantics(
      container: true,
      label: spoken(people),
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, person) in shown.indexed)
            Align(
              key: ValueKey('room_person_${person.id}'),
              alignment: AlignmentDirectional.centerStart,
              // Each picture but the last tucks under the next one.
              widthFactor: i == shown.length - 1 ? 1 : 0.75,
              child: RoomAvatar(
                person: person,
                size: size,
                avatarBuilder: avatarBuilder,
              ),
            ),
          if (more > 0)
            Padding(
              padding: EdgeInsetsDirectional.only(start: tokens.spacingXs),
              child: Text(
                '+$more',
                key: const ValueKey('room_people_more'),
                maxLines: 1,
                style: TextStyle(
                  color: tokens.secondaryForeground,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
