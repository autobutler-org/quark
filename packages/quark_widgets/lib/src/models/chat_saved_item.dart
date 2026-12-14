import 'package:flutter/foundation.dart';

/// One message on the reader's own saved list (#3562), as
/// `QuarkSavedMessageList` draws it: a line of its text, where it was
/// posted, and when.
///
/// The line is plaintext the caller opened; null means the message can't be
/// shown yet, such as one still waiting for its channel's key.
@immutable
class ChatSavedItem {
  /// Creates a saved message value.
  const ChatSavedItem({
    required this.messageId,
    required this.channelId,
    required this.channelName,
    required this.sentAt,
    this.line,
  });

  /// The message's id, what keys and callbacks carry.
  final String messageId;

  /// The id of the channel it was posted in.
  final String channelId;

  /// What the channel is called in a sentence, such as `#family` or the
  /// people in a direct message.
  final String channelName;

  /// When the message was sent, in the time zone it should be shown in.
  final DateTime sentAt;

  /// The message on one line, or null when it can't be shown yet.
  final String? line;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatSavedItem &&
          other.messageId == messageId &&
          other.channelId == channelId &&
          other.channelName == channelName &&
          other.sentAt == sentAt &&
          other.line == line;

  @override
  int get hashCode =>
      Object.hash(messageId, channelId, channelName, sentAt, line);
}
