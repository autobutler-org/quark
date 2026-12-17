import 'package:flutter/foundation.dart';

/// A suggestion to continue a run of quote-replies in a side conversation
/// (#4435), worked out on the reader's device from decrypted messages.
@immutable
class ChatBranchSuggestionItem {
  /// Creates a suggestion targeting [rootMessageId].
  const ChatBranchSuggestionItem({
    required this.rootMessageId,
    required this.rootAuthorName,
    required this.replyCount,
    this.rootPreview = '',
    this.isFromActiveReply = false,
  });

  /// The id of the original message the side conversation will branch from.
  final String rootMessageId;

  /// The name of the person who wrote the original message.
  final String rootAuthorName;

  /// How many quote-replies already trace back to [rootMessageId].
  final int replyCount;

  /// A short preview of the original message; empty when it has none.
  final String rootPreview;

  /// Whether the suggestion appeared because the user is currently writing a
  /// quote-reply in this chain.
  final bool isFromActiveReply;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatBranchSuggestionItem &&
          other.rootMessageId == rootMessageId &&
          other.rootAuthorName == rootAuthorName &&
          other.replyCount == replyCount &&
          other.rootPreview == rootPreview &&
          other.isFromActiveReply == isFromActiveReply;

  @override
  int get hashCode => Object.hash(
    rootMessageId,
    rootAuthorName,
    replyCount,
    rootPreview,
    isFromActiveReply,
  );
}
