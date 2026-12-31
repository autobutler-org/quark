import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/chat/chat_room_avatar.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens a sheet listing everyone in [channelId]'s voice room (#5939), as a
/// [QuarkRoomPanel] that follows [rooms]. It is where the app says who can't
/// be heard, and why, and where someone who [canRemove] takes another person
/// out (#6011).
Future<void> showChatRoomPeopleSheet(
  BuildContext context, {
  required ChatRoomController rooms,
  required int channelId,
  required bool canRemove,
}) => showQuarkSheet<void>(
  context,
  title: 'In voice',
  builder: (sheet) => ListenableBuilder(
    listenable: rooms,
    builder: (_, _) => QuarkRoomPanel(
      people: rooms.personItems(channelId),
      avatarBuilder: (_, id, size) =>
          ChatRoomAvatar(rooms: rooms, userId: id, size: size),
      onRemove: canRemove
          ? (id) => _remove(sheet, rooms, channelId, int.parse(id))
          : null,
    ),
  ),
);

Future<void> _remove(
  BuildContext context,
  ChatRoomController rooms,
  int channelId,
  int userId,
) async {
  final name = rooms.nameOf(userId);
  // Read before asking, so that joining again meanwhile is left alone.
  final stay = rooms.stayOf(channelId, userId)..ignore();
  final confirmed = await confirmDestructive(
    context,
    title: 'Remove $name from voice?',
    body: 'They leave the voice room at once. They can join again.',
    keyPrefix: 'remove_from_voice',
    confirmLabel: 'Remove',
  );
  if (!confirmed) return;
  try {
    if (await stay case final member?) await rooms.remove(channelId, member);
  } catch (e) {
    if (context.mounted) {
      showMessage(context, Errors.message(e, 'remove them from voice'));
    }
  }
}
