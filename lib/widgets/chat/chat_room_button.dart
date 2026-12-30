import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The [QuarkRoomButton] for [channel]'s voice room (#5939): joins it, leaving
/// any other, and leaves it. Rebuilt by its parent as [rooms] changes.
class ChatRoomButton extends StatelessWidget {
  /// Creates the button for [channel], called [title] in the room bar.
  const ChatRoomButton({
    required this.rooms,
    required this.channel,
    required this.title,
    required this.isWaitingForKey,
    super.key,
  });

  /// The app's voice rooms.
  final ChatRoomController rooms;

  /// The channel whose room this joins.
  final ChatChannel channel;

  /// What the room bar calls the channel.
  final String title;

  /// Whether this account doesn't hold the channel's key yet.
  final bool isWaitingForKey;

  /// Whether [channel] has a voice room this account can hear: not where
  /// members go by an alias, since a voice gives them away.
  static bool isFor(ChatRoomController rooms, ChatChannel channel) =>
      rooms.isOffered && !channel.anonymous && channel.canRead;

  /// What the button offers for [channel].
  @visibleForTesting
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
    onJoin: () => unawaited(rooms.join(channel, title: title)),
    onLeave: () => unawaited(rooms.leave()),
  );
}
