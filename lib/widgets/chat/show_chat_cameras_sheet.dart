import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens a sheet with the cameras of the voice room this device is in (#5845),
/// as a [QuarkCameraList] that follows [rooms]. Picking one closes it, so that
/// a refusal shows over the page.
Future<void> showChatCamerasSheet(
  BuildContext context, {
  required ChatRoomController rooms,
}) => showQuarkSheet<void>(
  context,
  title: 'Camera',
  builder: (context) => ListenableBuilder(
    listenable: rooms,
    builder: (_, _) => QuarkCameraList(
      cameras: [
        for (final camera in rooms.cameras) (id: camera.id, name: camera.name),
      ],
      selectedId: rooms.cameraId,
      onSelected: (id) {
        Navigator.of(context).pop();
        unawaited(rooms.chooseCamera(id));
      },
    ),
  ),
);
