import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_emoji_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the full emoji picker to react to message [messageId], and resolves to
/// the emoji picked, or null when it is dismissed. It lists the household's own
/// from [emoji] and follows them, so one added with [onAddEmoji] (#5433) is
/// there to pick as soon as the Quark has it. A null [onAddEmoji] leaves "Add
/// emoji" out.
///
/// App-coupled: it follows [ChatEmojiController]. Keys: those of
/// `ChatEmojiPicker`.
Future<String?> showReactionEmojiPicker(
  BuildContext context, {
  required String messageId,
  required ChatEmojiController emoji,
  VoidCallback? onAddEmoji,
}) => showDialog<String>(
  context: context,
  builder: (dialogContext) => ListenableBuilder(
    listenable: emoji,
    builder: (_, _) => ChatEmojiPicker(
      messageId: messageId,
      householdEmoji: emoji.emoji,
      onAddEmoji: onAddEmoji,
      onPick: (picked) => Navigator.of(dialogContext).pop(picked),
      onClose: () => Navigator.of(dialogContext).pop(),
    ),
  ),
);
