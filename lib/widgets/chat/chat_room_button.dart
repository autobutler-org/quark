import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The [QuarkRoomButton] for [channel]'s voice room (#5939): asks its parent to
/// join it, and leaves it. Rebuilt by its parent as [rooms] changes.
class ChatRoomButton extends StatelessWidget {
  /// Creates the button for [channel].
  const ChatRoomButton({
    required this.rooms,
    required this.channel,
    required this.isWaitingForKey,
    required this.onJoin,
    super.key,
  });

  /// The app's voice rooms.
  final ChatRoomController rooms;

  /// The channel whose room this joins.
  final ChatChannel channel;

  /// Whether this account doesn't hold the channel's key yet.
  final bool isWaitingForKey;

  /// Called to join, which the page asks about first while it is recording
  /// (#5943).
  final VoidCallback onJoin;

  /// Whether [channel] has a voice room this account can hear: not where
  /// members go by an alias, since a voice gives them away.
  static bool isFor(ChatRoomController rooms, ChatChannel channel) =>
      rooms.isOffered && !channel.anonymous && channel.canRead;

  /// What the button offers for [channel].
  static ChatRoomButtonState stateOf(
    ChatRoomController rooms,
    int channelId, {
    required bool isWaitingForKey,
  }) => switch (rooms.phase) {
    ChatRoomPhase.joining when rooms.channelId == channelId => .joining,
    _ when rooms.channelId == channelId => .leave,
    _ when isWaitingForKey => .waitingForKey,
    _ when rooms.isFull(channelId) => .full,
    _ => .join,
  };

  @override
  Widget build(BuildContext context) => QuarkRoomButton(
    state: stateOf(rooms, channel.id, isWaitingForKey: isWaitingForKey),
    onJoin: onJoin,
    onLeave: () => unawaited(rooms.leave()),
  );
}
