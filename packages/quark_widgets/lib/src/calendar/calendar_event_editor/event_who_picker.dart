import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_avatar.dart';
import '../../theme/quark_tokens.dart';
import 'event_who_chip.dart';

/// Whom an event is for (#4835): an **Everyone** chip, then a chip with each
/// of [people]'s avatar and name. More than one person can be chosen. The
/// chips wrap onto more lines rather than scroll sideways, so a household of
/// eight still fits a phone at a large text size.
///
/// It names who an event is for; it does not ask them anything.
///
/// Key prefixes: `event_who_everyone`, and `event_who_<username>` on each
/// person's chip.
class EventWhoPicker extends StatelessWidget {
  /// Creates the chips for [people].
  const EventWhoPicker({
    required this.people,
    required this.chosen,
    required this.household,
    required this.onEveryone,
    required this.onPerson,
    this.avatarBuilder,
    super.key,
  });

  /// Every username an event can be for, in the order shown.
  final List<String> people;

  /// The usernames it is for now.
  final List<String> chosen;

  /// Whether it is for everyone, which ticks **Everyone** alone.
  final bool household;

  /// Called by **Everyone**.
  final VoidCallback onEveryone;

  /// Called with the username of the person chip tapped.
  final ValueChanged<String> onPerson;

  /// Builds a person's picture at a diameter; null draws initials.
  final Widget Function(BuildContext context, String name, double size)?
  avatarBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final avatarBuilder = this.avatarBuilder;
    const avatarSize = 24.0;

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        EventWhoChip(
          id: 'everyone',
          avatar: Icon(
            QuarkIcons.group_outlined,
            size: 18,
            color: household ? tokens.primary : tokens.secondaryForeground,
          ),
          label: 'Everyone',
          selected: household,
          onPressed: onEveryone,
        ),
        for (final name in people)
          EventWhoChip(
            id: name,
            avatar: avatarBuilder == null
                ? QuarkAvatar(id: name, name: name, size: avatarSize)
                : SizedBox.square(
                    dimension: avatarSize,
                    child: ClipOval(
                      child: avatarBuilder(context, name, avatarSize),
                    ),
                  ),
            label: name,
            selected: !household && chosen.contains(name),
            onPressed: () => onPerson(name),
          ),
      ],
    );
  }
}
