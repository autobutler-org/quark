import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/services/chat_room_device.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The [QuarkRoomBar] of the voice room this device is in (#5939), fed by
/// [rooms]. It keeps clear of the bottom safe area itself. Rebuilt by its
/// parent as [rooms] changes.
///
/// Where the phone gives a choice of where the sound comes out (#5942), a
/// button shows the current one and moves on to the next, key
/// `room_bar_output`.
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

  /// What each output looks like and is called.
  static (IconData, String) _describe(ChatRoomOutput output) =>
      switch (output) {
        ChatRoomOutput.speaker => (QuarkIcons.volume_up, 'speaker'),
        ChatRoomOutput.earpiece => (QuarkIcons.smartphone, 'earpiece'),
        ChatRoomOutput.headset => (QuarkIcons.headphones, 'headphones'),
      };

  /// Null when the sound can come out of one place only.
  Widget? get _output {
    final outputs = rooms.outputs;
    if (outputs.length < 2) return null;
    final next = outputs[(outputs.indexOf(rooms.output) + 1) % outputs.length];
    final (icon, name) = _describe(rooms.output);
    return QuarkBarIconButton(
      key: const ValueKey('room_bar_output'),
      icon: icon,
      tooltip: 'Sound: $name. Switch to ${_describe(next).$2}',
      onPressed: () => rooms.setOutput(next),
    );
  }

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
        soundOutput: _output,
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
