import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_emoji_controller.dart';
import 'package:quark/controllers/chat_saved_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// This account's saved chat messages (#3562) as a `QuarkSavedMessageList`,
/// fed from [saved] and kept current as it changes, each channel named by
/// [channelName]. Choosing one fires [onOpen] with it; its remove button
/// fires [onRemove] with its message id.
///
/// Keys are `QuarkSavedMessageList`'s.
class ChatSavedListSheet extends StatelessWidget {
  /// Creates the list for [saved].
  const ChatSavedListSheet({
    required this.saved,
    required this.channelName,
    required this.shownLine,
    required this.onOpen,
    required this.onRemove,
    required this.emoji,
    super.key,
  });

  /// The saved list's controller.
  final ChatSavedController saved;

  /// What a channel is called in a sentence, by id.
  final String Function(int channelId) channelName;

  /// A message's line as it is shown: with nicknames for the people it
  /// mentions, given its channel.
  final String Function(int channelId, String line) shownLine;

  /// Goes to the message where it was posted.
  final ValueChanged<ChatSavedItem> onOpen;

  /// Takes a message off the list, by id.
  final ValueChanged<String> onRemove;

  /// The household's own emoji (#5366), drawn in each message's line.
  final ChatEmojiController emoji;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([saved, emoji]),
    builder: (context, _) {
      final error = saved.error;
      return QuarkSavedMessageList(
        saved: saved.items(channelName, shown: shownLine),
        isLoading: saved.isLoading,
        error: error == null
            ? null
            : Errors.message(error, 'load your saved messages'),
        hasMore: saved.hasMore,
        onLoadMore: () => saved.load(more: true),
        onOpen: onOpen,
        onRemove: onRemove,
        householdEmoji: emoji.emoji,
      );
    },
  );
}
