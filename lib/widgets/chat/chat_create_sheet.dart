import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The rows of the sheet a phone's `+` button opens over the chat channel
/// list (#4232): New channel and Message someone, the wide bar's two chips.
///
/// Each row closes the sheet and then runs its action. The rows carry the
/// chips' keys, `chat_new_channel` and `chat_message_someone`, so a test or
/// `.probe` script finds an action by one key at every width.
class ChatCreateSheet extends StatelessWidget {
  /// Creates the rows; each callback runs its action.
  const ChatCreateSheet({
    required this.onNewChannel,
    required this.onMessageSomeone,
    super.key,
  });

  /// Opens the sheet over [context] with these rows.
  static Future<void> show(
    BuildContext context, {
    required VoidCallback onNewChannel,
    required VoidCallback onMessageSomeone,
  }) => showQuarkSheet<void>(
    context,
    title: 'Start a conversation',
    builder: (_) => ChatCreateSheet(
      onNewChannel: onNewChannel,
      onMessageSomeone: onMessageSomeone,
    ),
  );

  /// Asks for a new channel's name and privacy and creates it.
  final VoidCallback onNewChannel;

  /// Picks one person or a few and opens their direct message.
  final VoidCallback onMessageSomeone;

  @override
  Widget build(BuildContext context) {
    VoidCallback closeThen(VoidCallback action) => () {
      Navigator.of(context).pop();
      action();
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          key: const ValueKey('chat_new_channel'),
          contentPadding: EdgeInsets.zero,
          leading: const Icon(QuarkIcons.add),
          title: const Text('New channel'),
          subtitle: const Text('Private or for everyone'),
          onTap: closeThen(onNewChannel),
        ),
        ListTile(
          key: const ValueKey('chat_message_someone'),
          contentPadding: EdgeInsets.zero,
          leading: const Icon(QuarkIcons.person_add_outlined),
          title: const Text('Message someone'),
          subtitle: const Text('One person, or a few'),
          onTap: closeThen(onMessageSomeone),
        ),
      ],
    );
  }
}
