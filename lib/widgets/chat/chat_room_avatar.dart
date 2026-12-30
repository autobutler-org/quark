import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/widgets/users/user_avatar.dart';

/// The picture of someone in a voice room (#5939), named by [rooms]. It is
/// what the room widgets' avatar builders draw.
class ChatRoomAvatar extends StatelessWidget {
  /// Creates the picture of account [userId], [size] across.
  const ChatRoomAvatar({
    required this.rooms,
    required this.userId,
    required this.size,
    super.key,
  });

  /// The app's voice rooms.
  final ChatRoomController rooms;

  /// The account's id, as a `ChatRoomPersonItem` carries it.
  final String userId;

  /// The diameter of the circle.
  final double size;

  @override
  Widget build(BuildContext context) {
    final id = int.parse(userId);
    return UserAvatar(
      userId: id,
      name: rooms.nameOf(id),
      version: rooms.avatarVersionOf(id),
      size: size,
    );
  }
}
