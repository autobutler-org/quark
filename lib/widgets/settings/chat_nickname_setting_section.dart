import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_nicknames_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings section for the nickname an account goes by in chat (#5386):
/// what it is now, and a dialog to choose, change or clear it, both from
/// [ChatNicknamesController]. It says where the nickname shows and that the
/// Quark keeps it unencrypted.
///
/// App-coupled: the controller talks to the Quark. Shown while signed in to an
/// account that has Chat; it takes no space on a Quark without nicknames.
///
/// Keys: `settings_chat_nickname`, and those of `QuarkNameDialog`.
///
/// ```dart
/// if (settings.hasApp(AppId.chat)) const ChatNicknameSettingSection()
/// ```
class ChatNicknameSettingSection extends StatefulWidget {
  /// Creates the section. A test passes its own [controller].
  const ChatNicknameSettingSection({this.controller, super.key});

  /// The nicknames; the app's [ChatNicknamesController] when null.
  final ChatNicknamesController? controller;

  /// Where a nickname shows, and who can read it.
  static const String explanation =
      'People see it in every chat except anonymous channels, where it never '
      'appears. Your username stays in the member list. The nickname is stored '
      'on your Quark unencrypted, like your username.';

  @override
  State<ChatNicknameSettingSection> createState() =>
      ChatNicknameSettingSectionState();
}

/// The state of [ChatNicknameSettingSection]: loads the nickname once and
/// holds the dialog's progress.
class ChatNicknameSettingSectionState
    extends State<ChatNicknameSettingSection> {
  late final ChatNicknamesController _nicknames =
      widget.controller ?? ChatNicknamesController.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_nicknames.load());
  }

  Future<void> _edit() async {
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
          initialName: _nicknames.mine ?? '',
          maxLength: ChatNicknamesController.maxLength,
          // Leaving it empty goes back to the username.
          allowEmpty: true,
          isSubmitting: submitting.value,
          error: error.value,
          onSubmit: (nickname) async {
            submitting.value = true;
            error.value = null;
            try {
              await _nicknames.setMine(nickname);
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

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _nicknames,
    builder: (context, _) => !_nicknames.isSupported
        ? const SizedBox.shrink()
        : QuarkSection(
            title: 'Chat nickname',
            child: SettingsRow(
              key: const ValueKey('settings_chat_nickname'),
              leading: const Icon(QuarkIcons.edit_outlined),
              title: Text(_nicknames.mine ?? 'Choose a nickname'),
              subtitle: const Text(ChatNicknameSettingSection.explanation),
              onTap: _edit,
            ),
          ),
  );
}
