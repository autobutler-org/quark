import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_emoji_controller.dart';
import 'package:quark/services/chat_emoji_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens `QuarkAddEmojiDialog` to add a household emoji (#5366) through
/// [emoji]. The picture is picked from this device, and one over the Quark's
/// size limit is refused before it is read. The dialog closes once the Quark
/// has taken the emoji and stays open with the reason when it hasn't.
/// Completes when it closes.
Future<void> showAddHouseholdEmoji(
  BuildContext context, {
  required ChatEmojiController emoji,
}) {
  // Not disposed: the dialog still rebuilds from them while it animates out.
  final picked = ValueNotifier<({String name, Uint8List bytes})?>(null);
  final error = ValueNotifier<String?>(null);
  final isSubmitting = ValueNotifier(false);

  Future<void> pick() async {
    try {
      final file = await FilePicker.pickFile(type: FileType.image);
      if (file == null) return;
      if ((await file.length() ?? 0) > ChatEmojiService.maxBytes) {
        error.value = Errors.pictureTooLarge;
        return;
      }
      picked.value = (name: file.name, bytes: await file.readAsBytes());
      error.value = null;
    } catch (e) {
      error.value = Errors.message(e, 'open the picture');
    }
  }

  Future<void> submit(BuildContext ctx, String name) async {
    final picture = picked.value;
    if (picture == null || isSubmitting.value) return;
    isSubmitting.value = true;
    error.value = null;
    try {
      await emoji.add(name, bytes: picture.bytes, filename: picture.name);
      if (ctx.mounted) Navigator.of(ctx).pop();
    } catch (e) {
      error.value = Errors.message(e, 'add the emoji');
    } finally {
      isSubmitting.value = false;
    }
  }

  return showDialog<void>(
    context: context,
    builder: (_) => ListenableBuilder(
      listenable: Listenable.merge([emoji, picked, error, isSubmitting]),
      builder: (ctx, _) => QuarkAddEmojiDialog(
        // Decoded at about the size drawn, not the photo's own.
        image: switch (picked.value) {
          null => null,
          final picture => ResizeImage(MemoryImage(picture.bytes), width: 128),
        },
        validator: (name) =>
            Errors.emojiName(name, isTaken: emoji.isTaken(name)),
        isSubmitting: isSubmitting.value,
        error: error.value,
        onPickImage: () => unawaited(pick()),
        onSubmit: (name) => unawaited(submit(ctx, name)),
        onCancel: () => Navigator.of(ctx).pop(),
      ),
    ),
  );
}
