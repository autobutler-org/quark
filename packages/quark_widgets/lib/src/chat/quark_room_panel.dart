import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/chat_room_person_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_room_panel/room_person_row.dart';

/// Everyone in a channel's voice room (#5938): each person's picture and
/// name, who is talking, and a line for someone whose voice cannot be played,
/// with the reason the app supplies.
///
/// Nobody's mute is shown, because the app cannot know it: a muted person
/// looks like a quiet one. The ring of someone talking pulses, and holds
/// still under reduced motion.
///
/// With [onRemove], everyone but the person looking has a button that takes
/// them out of the room (#6011).
///
/// It is as tall as its rows and does not scroll by itself, so it goes in a
/// `QuarkSheet` or another scroll view. [error] takes the place of the
/// people, and [isLoading] shows a `QuarkLoader` until there are some.
/// [noPhoneText] is always at the foot: a room is no way to call for help.
///
/// Key prefixes: `room_panel` on the panel, `room_panel_person_<id>` on each
/// row, `room_panel_talking_<id>` on the word "Talking",
/// `room_panel_unplayable_<id>` on the reason a voice cannot be played,
/// `room_panel_remove_<id>` on the button that takes them out,
/// `room_ring_<id>` on a ring, `room_panel_loading`, `room_panel_error` and
/// `room_panel_empty` on what stands in for the rows, and
/// `room_panel_no_phone` on the line at the foot.
///
/// ```dart
/// QuarkRoomPanel(people: controller.people, onRemove: controller.remove);
/// ```
class QuarkRoomPanel extends StatelessWidget {
  /// Creates the panel for [people].
  const QuarkRoomPanel({
    required this.people,
    this.isLoading = false,
    this.error,
    this.avatarBuilder,
    this.onRemove,
    super.key,
  });

  /// Everyone in the room, in the order to show them.
  final List<ChatRoomPersonItem> people;

  /// Whether who is in the room is still being fetched.
  final bool isLoading;

  /// Why who is in the room could not be fetched, or null.
  final String? error;

  /// Builds a person's picture from their id at a diameter; null draws their
  /// initials.
  final Widget Function(BuildContext context, String id, double size)?
  avatarBuilder;

  /// Asks to take the person with this id out of the room. Null when the person
  /// looking may not, and then nobody has the button.
  final ValueChanged<String>? onRemove;

  /// What the panel says with nobody in the room.
  static const String emptyText = 'Nobody is in voice right now.';

  /// What the panel says at its foot, whoever is in the room.
  static const String noPhoneText =
      "Voice rooms can't call phone numbers or reach emergency services.";

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onRemove = this.onRemove;
    final Widget? standIn = error != null
        ? Text(
            error,
            key: const ValueKey('room_panel_error'),
            style: TextStyle(color: tokens.error),
          )
        : people.isNotEmpty
        ? null
        : isLoading
        ? const Center(child: QuarkLoader(key: ValueKey('room_panel_loading')))
        : Text(
            emptyText,
            key: const ValueKey('room_panel_empty'),
            style: TextStyle(color: tokens.mutedForeground),
          );
    return KeyedSubtree(
      key: const ValueKey('room_panel'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (standIn != null)
            Padding(padding: EdgeInsets.all(tokens.spacingMd), child: standIn)
          else
            for (final person in people)
              RoomPersonRow(
                person: person,
                avatarBuilder: avatarBuilder,
                onRemove: onRemove == null || person.isYou
                    ? null
                    : () => onRemove(person.id),
              ),
          Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Text(
              noPhoneText,
              key: const ValueKey('room_panel_no_phone'),
              style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}
