import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens a sheet with the microphones of the voice room this device is in
/// (#5986), refreshing the list first (#6038), as a [QuarkMicrophoneList] that
/// follows [rooms]. Picking one closes it, so that a refusal shows over the
/// page.
Future<void> showChatMicrophonesSheet(
  BuildContext context, {
  required ChatRoomController rooms,
}) {
  unawaited(rooms.refreshMicrophones());
  return showQuarkSheet<void>(
    context,
    title: 'Microphone',
    builder: (context) => ListenableBuilder(
      listenable: rooms,
      builder: (_, _) => QuarkMicrophoneList(
        microphones: [
          for (final microphone in rooms.microphones)
            ChatMicrophoneItem(id: microphone.id, name: microphone.name),
        ],
        selectedId: rooms.microphoneId,
        onSelected: (id) {
          Navigator.of(context).pop();
          unawaited(rooms.chooseMicrophone(id));
        },
      ),
    ),
  );
}
