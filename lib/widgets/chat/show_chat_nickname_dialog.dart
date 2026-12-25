import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_nicknames_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Asks for the signed-in account's chat nickname (#5386) and saves it through
/// [nicknames]; empty goes back to the username. Settings and a chat's member
/// list both open it.
///
/// App-coupled: the controller talks to the Quark, and `Errors` words why it
/// refused. Keys: those of `QuarkNameDialog`.
Future<void> showChatNicknameDialog(
  BuildContext context,
  ChatNicknamesController nicknames,
) async {
  // Not disposed: the closing dialog still listens to them.
  final submitting = ValueNotifier(false);
  final error = ValueNotifier<String?>(null);
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => ListenableBuilder(
      listenable: Listenable.merge([submitting, error]),
      builder: (dialogContext, _) => QuarkNameDialog(
        title: 'Chat nickname',
        label: 'Nickname',
        submitLabel: 'Save',
        initialName: nicknames.mine ?? '',
        maxLength: ChatNicknamesController.maxLength,
        // Leaving it empty goes back to the username.
        allowEmpty: true,
        notice: (_) =>
            'People see it in every chat except anonymous channels. It is '
            'stored on your Quark unencrypted.',
        isSubmitting: submitting.value,
        error: error.value,
        onSubmit: (nickname) async {
          submitting.value = true;
          error.value = null;
          try {
            await nicknames.setMine(nickname);
            if (dialogContext.mounted) Navigator.of(dialogContext).pop();
          } catch (e) {
            error.value = Errors.chatNickname(e, 'save the nickname');
          } finally {
            submitting.value = false;
          }
        },
        onCancel: () => Navigator.of(dialogContext).pop(),
      ),
    ),
  );
}
