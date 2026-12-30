import 'package:flutter/widgets.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/widgets/chat/chat_room_avatar.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The [QuarkFloatingWindow] with one person's camera in the voice room this
/// device is in (#5845), fed by [rooms]. Rebuilt by its parent as [rooms]
/// changes.
class RoomPictureWindow extends StatelessWidget {
  /// Creates the window showing [item].
  const RoomPictureWindow({
    required this.rooms,
    required this.item,
    required this.onOpen,
    super.key,
  });

  /// The app's voice rooms.
  final ChatRoomController rooms;

  /// Whose camera it shows, `ChatRoomController.windowPicture`.
  final ChatRoomPictureItem item;

  /// Goes to the channel with this id.
  final ValueChanged<int> onOpen;

  @override
  Widget build(BuildContext context) => QuarkFloatingWindow(
    title: '${item.person.name} in ${rooms.title}',
    isPlaying: true,
    onPlayPause: null,
    onExpand: () {
      if (rooms.channelId case final id?) onOpen(id);
    },
    onClose: rooms.closeWindow,
    child: QuarkRoomPicture(
      key: ValueKey('room_window_${item.person.id}'),
      item: item,
      pictureBuilder: (_, id) =>
          rooms.pictureOf(int.parse(id)) ?? const SizedBox.expand(),
      avatarBuilder: (_, id, size) =>
          ChatRoomAvatar(rooms: rooms, userId: id, size: size),
    ),
  );
}
