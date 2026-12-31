import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The [QuarkRoomBar] of the voice room this device is in (#5939), fed by
/// [rooms]. It keeps clear of the bottom safe area itself. Rebuilt by its
/// parent as [rooms] changes.
class ChatRoomBar extends StatelessWidget {
  /// Creates the bar for the room [rooms] is in.
  const ChatRoomBar({
    required this.rooms,
    required this.onOpen,
    required this.onChooseMicrophone,
    super.key,
  });

  /// The app's voice rooms.
  final ChatRoomController rooms;

  /// Goes to the channel with this id.
  final ValueChanged<int> onOpen;

  /// Shows the microphones to choose from, while there are several.
  final VoidCallback onChooseMicrophone;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: QuarkTokens.of(context).card,
    child: SafeArea(
      top: false,
      child: QuarkRoomBar(
        title: rooms.title,
        talkingNames: rooms.talkingNames,
        isMuted: rooms.isMuted,
        canTalk: rooms.canTalk,
        isReconnecting: rooms.phase == ChatRoomPhase.reconnecting,
        onMutedChanged: (muted) => unawaited(rooms.setMuted(muted)),
        isCameraOn: rooms.isCameraOn,
        onCameraChanged: rooms.offersCamera
            ? (on) => unawaited(rooms.setCameraOn(on))
            : null,
        onChooseMicrophone: rooms.microphones.isEmpty
            ? null
            : onChooseMicrophone,
        onLeave: () => unawaited(rooms.leave()),
        onOpen: () {
          if (rooms.channelId case final id?) onOpen(id);
        },
      ),
    ),
  );
}
