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
/// It is as tall as its rows and does not scroll by itself, so it goes in a
/// `QuarkSheet` or another scroll view. [error] takes the place of the
/// people, and [isLoading] shows a `QuarkLoader` until there are some.
///
/// Key prefixes: `room_panel` on the panel, `room_panel_person_<id>` on each
/// row, `room_panel_talking_<id>` on the word "Talking",
/// `room_panel_unplayable_<id>` on the reason a voice cannot be played,
/// `room_ring_<id>` on a ring, and `room_panel_loading`, `room_panel_error`
/// and `room_panel_empty` on what stands in for the rows.
///
/// ```dart
/// QuarkRoomPanel(people: controller.people);
/// ```
class QuarkRoomPanel extends StatelessWidget {
  /// Creates the panel for [people].
  const QuarkRoomPanel({
    required this.people,
    this.isLoading = false,
    this.error,
    this.avatarBuilder,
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

  /// What the panel says with nobody in the room.
  static const String emptyText = 'Nobody is in voice right now.';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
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
      child: standIn != null
          ? Padding(padding: EdgeInsets.all(tokens.spacingMd), child: standIn)
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final person in people)
                  RoomPersonRow(person: person, avatarBuilder: avatarBuilder),
              ],
            ),
    );
  }
}
