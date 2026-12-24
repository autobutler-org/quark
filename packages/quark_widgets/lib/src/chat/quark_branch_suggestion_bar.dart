import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/chat_branch_suggestion_item.dart';
import '../theme/quark_tokens.dart';
import 'chat_markdown.dart';
import 'chat_preview_text.dart';

/// A calm card above the chat composer suggesting that a run of quote-replies
/// continue in a side conversation (#4435), so the main channel stays easy to
/// read.
///
/// The caller works out [suggestion] from decrypted messages on the device and
/// decides when to show or hide the card. Tapping "Start side conversation"
/// fires [onAccept]; tapping "Not now" fires [onDismiss]. Nothing animates.
///
/// Key prefixes: `branch_suggestion_<rootMessageId>` on the card,
/// `branch_suggestion_accept_<rootMessageId>` on the start button, and
/// `branch_suggestion_dismiss_<rootMessageId>` on the dismiss button.
///
/// ```dart
/// QuarkBranchSuggestionBar(
///   suggestion: ChatBranchSuggestionItem(
///     rootMessageId: '12',
///     rootAuthorName: 'Ada',
///     replyCount: 3,
///     rootPreview: 'The sink is leaking',
///   ),
///   onAccept: () => openSideConversation('12'),
///   onDismiss: () => dismissSuggestion('12'),
/// );
/// ```
class QuarkBranchSuggestionBar extends StatelessWidget {
  /// Creates the suggestion card for [suggestion].
  const QuarkBranchSuggestionBar({
    required this.suggestion,
    required this.onAccept,
    required this.onDismiss,
    this.householdEmoji = const {},
    super.key,
  });

  /// Which message the repeated replies trace back to and how many there are.
  final ChatBranchSuggestionItem suggestion;

  /// Called when the user chooses to open the side conversation.
  final VoidCallback onAccept;

  /// Called when the user dismisses the suggestion for now.
  final VoidCallback onDismiss;

  /// The household's own emoji by name (#5366), each with its picture, drawn in
  /// the message named.
  final Map<String, ImageProvider> householdEmoji;

  /// Plain-spoken heading for [suggestion].
  static String titleFor(ChatBranchSuggestionItem suggestion) =>
      suggestion.isFromActiveReply
      ? 'Continue in a side conversation?'
      : 'Move these replies to a side conversation?';

  /// Plain-spoken explanation naming the message and how many replies it has.
  static String bodyFor(ChatBranchSuggestionItem suggestion) {
    final count = suggestion.replyCount;
    final replies = count == 1 ? '1 reply' : '$count replies';
    final preview = ChatMarkdown.oneLine(suggestion.rootPreview).trim();
    final about = preview.isEmpty
        ? '$replies to ${suggestion.rootAuthorName}.'
        : '$replies to ${suggestion.rootAuthorName}: "$preview".';
    return '$about New replies stay together without crowding the channel.';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final id = suggestion.rootMessageId;
    return Padding(
      key: ValueKey('branch_suggestion_$id'),
      padding: EdgeInsets.fromLTRB(
        tokens.spacingSm,
        tokens.spacingSm,
        tokens.spacingSm,
        0,
      ),
      child: Semantics(
        liveRegion: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: tokens.card,
            border: Border.all(color: tokens.primary),
            borderRadius: BorderRadius.circular(tokens.radiusMd),
          ),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              tokens.spacingMd,
              tokens.spacingSm,
              tokens.spacingMd,
              tokens.spacingXs,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.only(top: tokens.spacingXs / 2),
                  child: Icon(
                    QuarkIcons.side_conversation,
                    size: 20,
                    color: tokens.primary,
                  ),
                ),
                SizedBox(width: tokens.spacingSm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        titleFor(suggestion),
                        style: TextStyle(
                          color: tokens.foreground,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      SizedBox(height: tokens.spacingXs),
                      ChatPreviewText(
                        bodyFor(suggestion),
                        maxLines: 3,
                        householdEmoji: householdEmoji,
                        style: TextStyle(color: tokens.mutedForeground),
                      ),
                      Wrap(
                        spacing: tokens.spacingSm,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          TextButton.icon(
                            key: ValueKey('branch_suggestion_accept_$id'),
                            onPressed: onAccept,
                            icon: const Icon(
                              QuarkIcons.side_conversation,
                              size: 18,
                            ),
                            label: const Text('Start side conversation'),
                          ),
                          TextButton(
                            key: ValueKey('branch_suggestion_dismiss_$id'),
                            onPressed: onDismiss,
                            style: TextButton.styleFrom(
                              foregroundColor: tokens.secondaryForeground,
                            ),
                            child: const Text('Not now'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
