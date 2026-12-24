import 'package:material_ui/material_ui.dart';
import 'package:quark/models/chat_search_entry.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The saved messages of a channel that match a search (#2429), in the order
/// given: each one's text over who sent it and the day. A tap fires [onOpen]
/// with its id, for the caller to go to it in the channel.
///
/// It takes the place of the channel's messages while a query is typed, since
/// a match may be far back and not loaded.
///
/// Key prefix: `chat_search_result_<messageId>` on each row.
class ChatSearchResults extends StatelessWidget {
  /// Creates the list of [results].
  const ChatSearchResults({
    required this.results,
    required this.nameOf,
    required this.shownText,
    required this.onOpen,
    this.householdEmoji = const {},
    super.key,
  });

  /// The matches, in the order to show them.
  final List<ChatSearchEntry> results;

  /// What an account, or a pseudonym in an anonymous channel, is called.
  final String Function(int userId) nameOf;

  /// A message's text as it is shown: with nicknames for the people it
  /// mentions.
  final String Function(String text) shownText;

  /// Goes to a message, by id.
  final ValueChanged<int> onOpen;

  /// The household's own emoji by name (#5366), each with its picture, drawn in
  /// each message's text.
  final Map<String, ImageProvider> householdEmoji;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ListView.builder(
      itemCount: results.length,
      itemBuilder: (context, index) {
        final entry = results[index];
        final sent = entry.sentAt.toLocal();
        final day =
            '${CalendarLabels.month(sent.month)} ${sent.day}, ${sent.year}';
        final author = entry.authorId;
        return ListTile(
          key: ValueKey('chat_search_result_${entry.id}'),
          title: ChatPreviewText(
            shownText(entry.text),
            maxLines: 3,
            householdEmoji: householdEmoji,
            style: TextStyle(color: tokens.foreground),
          ),
          subtitle: Text(
            author == null ? day : '${nameOf(author)} · $day',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: tokens.mutedForeground),
          ),
          onTap: () => onOpen(entry.id),
        );
      },
    );
  }
}
