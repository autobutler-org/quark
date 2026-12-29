import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_bar_chip.dart';
import '../models/chat_encryption_status.dart';
import '../models/chat_room_button_state.dart';
import 'quark_encryption_notice.dart';

/// The button in a channel's header that joins and leaves its voice room
/// (#5938).
///
/// Only [ChatRoomButtonState.join] and [ChatRoomButtonState.leave] can be
/// pressed. The other states keep the button in place, disabled, with its
/// tooltip saying why: the room is full, the channel's key has not arrived,
/// or [unavailableReason]. While joining it shows a `QuarkLoader`.
///
/// It is a [QuarkBarChip], so on a phone it is an icon whose tooltip carries
/// the words. Each state has an icon of its own.
///
/// Key prefix: `room_button` on the button.
///
/// ```dart
/// QuarkRoomButton(
///   state: ChatRoomButtonState.join,
///   onJoin: controller.join,
///   onLeave: controller.leave,
/// );
/// ```
class QuarkRoomButton extends StatelessWidget {
  /// Creates the button in [state].
  const QuarkRoomButton({
    required this.state,
    required this.onJoin,
    required this.onLeave,
    this.unavailableReason,
    super.key,
  });

  /// What the button offers.
  final ChatRoomButtonState state;

  /// Called when Join voice is pressed.
  final VoidCallback onJoin;

  /// Called when Leave voice is pressed.
  final VoidCallback onLeave;

  /// Why the room can't be used, as a sentence from the app, for
  /// [ChatRoomButtonState.unavailable].
  final String? unavailableReason;

  @override
  Widget build(BuildContext context) {
    final (icon, label, tooltip) = switch (state) {
      ChatRoomButtonState.join => (
        QuarkIcons.headphones,
        'Join voice',
        'Join voice',
      ),
      ChatRoomButtonState.joining => (
        QuarkIcons.headphones,
        'Joining',
        'Joining voice',
      ),
      ChatRoomButtonState.leave => (
        QuarkIcons.leave_room,
        'Leave voice',
        'Leave voice',
      ),
      ChatRoomButtonState.full => (
        QuarkIcons.group_outlined,
        'Voice is full',
        'Voice is full. You can join when someone leaves.',
      ),
      ChatRoomButtonState.waitingForKey => (
        QuarkIcons.key,
        'Waiting for key',
        QuarkEncryptionNotice.titleOf(ChatEncryptionStatus.waitingForKey),
      ),
      ChatRoomButtonState.unavailable => (
        QuarkIcons.headset_off,
        'Voice unavailable',
        unavailableReason ?? 'Voice unavailable',
      ),
    };
    return QuarkBarChip(
      key: const ValueKey('room_button'),
      icon: icon,
      label: label,
      tooltip: tooltip,
      isBusy: state == ChatRoomButtonState.joining,
      active: state == ChatRoomButtonState.leave,
      onPressed: switch (state) {
        ChatRoomButtonState.join => onJoin,
        ChatRoomButtonState.leave => onLeave,
        _ => null,
      },
    );
  }
}
