import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/widgets/chat/chat_room_button.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The **Join** button on a message that says someone is in voice (#5944). It
/// joins the direct message's room as it is now, however old the message is,
/// and otherwise says why it can't be pressed, such as that you are in it.
///
/// Key: `message_join_room_<messageId>`.
class ChatInVoiceJoinButton extends StatelessWidget {
  /// Creates the button on message [messageId] in [channel], called [title] in
  /// the room bar.
  const ChatInVoiceJoinButton({
    required this.rooms,
    required this.channel,
    required this.title,
    required this.isWaitingForKey,
    required this.messageId,
    super.key,
  });

  /// The app's voice rooms.
  final ChatRoomController rooms;

  /// The direct message whose room this joins.
  final ChatChannel channel;

  /// What the room bar calls the direct message.
  final String title;

  /// Whether this account doesn't hold the direct message's key yet.
  final bool isWaitingForKey;

  /// The message it is on.
  final String messageId;

  /// Whether [channel]'s messages get the button: only a direct message's, in
  /// a build with voice rooms.
  static bool isFor(ChatRoomController rooms, ChatChannel channel) =>
      channel.isDirect && ChatRoomButton.isFor(rooms, channel);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: rooms,
    builder: (context, _) {
      final state = ChatRoomButton.stateOf(
        rooms,
        channel.id,
        isWaitingForKey: isWaitingForKey,
      );
      return TextButton(
        key: ValueKey('message_join_room_$messageId'),
        onPressed: state == ChatRoomButtonState.join
            ? () => unawaited(rooms.join(channel, title: title))
            : null,
        child: Text(switch (state) {
          ChatRoomButtonState.join => 'Join',
          ChatRoomButtonState.joining => 'Joining',
          ChatRoomButtonState.leave => "You're in voice",
          ChatRoomButtonState.full => 'Voice is full',
          ChatRoomButtonState.waitingForKey => 'Waiting for key',
          ChatRoomButtonState.unavailable => 'Voice unavailable',
        }),
      );
    },
  );
}
