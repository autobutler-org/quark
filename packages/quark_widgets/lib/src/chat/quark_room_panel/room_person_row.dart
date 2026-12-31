import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/chat_room_person_item.dart';
import '../../theme/quark_tokens.dart';
import '../quark_room_people/room_avatar.dart';

/// One person in a `QuarkRoomPanel` (#5938): their picture, ringed while they
/// talk, their name, the word "Talking", and under it why their voice cannot
/// be played when it cannot. A screen reader hears it all as one item. Beside
/// it is the button that takes them out of the room, with [onRemove].
///
/// Key prefixes: `room_panel_person_<id>` on the row,
/// `room_panel_talking_<id>` on the word, `room_panel_unplayable_<id>` on the
/// reason and `room_panel_remove_<id>` on the button.
///
/// ```dart
/// RoomPersonRow(person: person);
/// ```
class RoomPersonRow extends StatelessWidget {
  /// Creates the row for [person].
  const RoomPersonRow({
    required this.person,
    this.avatarBuilder,
    this.onRemove,
    super.key,
  });

  /// Whose row it is.
  final ChatRoomPersonItem person;

  /// Builds a person's picture from their id at a diameter; null draws their
  /// initials.
  final Widget Function(BuildContext context, String id, double size)?
  avatarBuilder;

  /// Asks to take them out of the room. Null draws no button.
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final reason = person.unplayableReason;
    final row = MergeSemantics(
      key: ValueKey('room_panel_person_${person.id}'),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingXs,
        ),
        child: Row(
          spacing: tokens.spacingSm,
          children: [
            RoomAvatar(person: person, size: 40, avatarBuilder: avatarBuilder),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    person.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: tokens.foreground, fontSize: 14),
                  ),
                  if (person.isTalking)
                    Text(
                      'Talking',
                      key: ValueKey('room_panel_talking_${person.id}'),
                      style: TextStyle(
                        color: tokens.mutedForeground,
                        fontSize: 12,
                      ),
                    ),
                  if (reason != null)
                    Row(
                      key: ValueKey('room_panel_unplayable_${person.id}'),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: tokens.spacingXs,
                      children: [
                        Icon(
                          QuarkIcons.volume_off,
                          size: 16,
                          color: tokens.warning,
                        ),
                        Expanded(
                          child: Text(
                            reason,
                            style: TextStyle(
                              color: tokens.mutedForeground,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (onRemove == null) return row;
    return Row(
      children: [
        Expanded(child: row),
        IconButton(
          key: ValueKey('room_panel_remove_${person.id}'),
          icon: const Icon(QuarkIcons.remove_circle_outline, size: 20),
          tooltip: 'Remove ${person.name} from voice',
          color: tokens.mutedForeground,
          onPressed: onRemove,
        ),
        SizedBox(width: tokens.spacingXs),
      ],
    );
  }
}
