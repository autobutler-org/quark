import 'package:material_ui/material_ui.dart';

import '../core/quark_avatar.dart';
import '../theme/quark_tokens.dart';
import 'calendar_labels.dart';

/// Whose a calendar event is, as a small row of overlapping avatars (#4835):
/// the first [maxShown] of [people], then "+2" for the rest.
///
/// Each avatar is the person's picture from [avatarBuilder], or their
/// initials without one. Empty [people] draws nothing, which is how an event
/// for everyone, or a calendar with nobody to tell apart, shows no one. A
/// screen reader hears "For Ada and Sam".
///
/// Key prefixes: `event_people_more` on the "+N" count, and `avatar_<name>`
/// on each initials avatar, from `QuarkAvatar`.
///
/// ```dart
/// CalendarEventPeople(people: item.people);
/// ```
class CalendarEventPeople extends StatelessWidget {
  /// Creates the row for [people].
  const CalendarEventPeople({
    required this.people,
    this.size = 20,
    this.maxShown = 3,
    this.avatarBuilder,
    super.key,
  });

  /// The usernames of the people the event is for, in order.
  final List<String> people;

  /// Each avatar's diameter.
  final double size;

  /// How many avatars show before the rest become a count.
  final int maxShown;

  /// Builds a person's picture at a diameter; null draws initials.
  final Widget Function(BuildContext context, String name, double size)?
  avatarBuilder;

  @override
  Widget build(BuildContext context) {
    if (people.isEmpty) return const SizedBox.shrink();
    final tokens = QuarkTokens.of(context);
    final avatarBuilder = this.avatarBuilder;
    final shown = people.take(maxShown).toList();
    final more = people.length - shown.length;
    // A ring in the card's color keeps overlapping circles apart.
    const ring = 1.5;

    return Semantics(
      label: CalendarLabels.forPeople(people),
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, name) in shown.indexed)
            Align(
              alignment: Alignment.centerLeft,
              // Each avatar but the last tucks under the next one.
              widthFactor: i == shown.length - 1 ? 1 : 0.7,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: tokens.card, width: ring),
                ),
                child: avatarBuilder == null
                    ? QuarkAvatar(id: name, name: name, size: size - ring * 2)
                    : SizedBox.square(
                        dimension: size - ring * 2,
                        child: ClipOval(
                          child: avatarBuilder(context, name, size - ring * 2),
                        ),
                      ),
              ),
            ),
          if (more > 0)
            Padding(
              padding: const EdgeInsets.only(left: 3),
              child: Text(
                '+$more',
                key: const ValueKey('event_people_more'),
                maxLines: 1,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: tokens.secondaryForeground,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
