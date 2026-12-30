import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/widgets/chat/chat_room_button.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The **Join** button on a message that says someone is in voice (#5944). It
/// asks its parent to join the direct message's room as it is now, however old
/// the message is, and otherwise says why it can't be pressed. It is gone while
/// you are in the room (#5985).
///
/// Key: `message_join_room_<messageId>`.
class ChatInVoiceJoinButton extends StatelessWidget {
  /// Creates the button on message [messageId] in [channel].
  const ChatInVoiceJoinButton({
    required this.rooms,
    required this.channel,
    required this.isWaitingForKey,
    required this.messageId,
    required this.onJoin,
    super.key,
  });

  /// The app's voice rooms.
  final ChatRoomController rooms;

  /// The direct message whose room this joins.
  final ChatChannel channel;

  /// Whether this account doesn't hold the direct message's key yet.
  final bool isWaitingForKey;

  /// The message it is on.
  final String messageId;

  /// Called to join, which the page asks about first while it is recording
  /// (#5943).
  final VoidCallback onJoin;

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
      // The voice bar already says you are in it.
      if (state == ChatRoomButtonState.leave) return const SizedBox.shrink();
      return TextButton(
        key: ValueKey('message_join_room_$messageId'),
        onPressed: state == ChatRoomButtonState.join ? onJoin : null,
        child: Text(switch (state) {
          ChatRoomButtonState.join => 'Join',
          ChatRoomButtonState.joining || ChatRoomButtonState.leave => 'Joining',
          ChatRoomButtonState.full => 'Voice is full',
          ChatRoomButtonState.waitingForKey => 'Waiting for key',
          ChatRoomButtonState.unavailable => 'Voice unavailable',
        }),
      );
    },
  );
}
