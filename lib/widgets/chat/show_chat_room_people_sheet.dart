import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/widgets/chat/chat_room_avatar.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens a sheet listing everyone in [channelId]'s voice room (#5939), as a
/// [QuarkRoomPanel] that follows [rooms]. It is where the app says who can't
/// be heard, and why.
Future<void> showChatRoomPeopleSheet(
  BuildContext context, {
  required ChatRoomController rooms,
  required int channelId,
}) => showQuarkSheet<void>(
  context,
  title: 'In voice',
  builder: (_) => ListenableBuilder(
    listenable: rooms,
    builder: (_, _) => QuarkRoomPanel(
      people: rooms.personItems(channelId),
      avatarBuilder: (_, id, size) =>
          ChatRoomAvatar(rooms: rooms, userId: id, size: size),
    ),
  ),
);
