import 'package:flutter/foundation.dart';

/// One message on a channel's shared pinned messages list (#5498), as
/// `QuarkPinnedMessageList` draws it: who wrote it, when it was sent, who
/// pinned it, and its decrypted preview line — or [waitingForKey] when the
/// member does not hold the channel's key version yet.
@immutable
class ChatPinnedItem {
  /// Creates a pinned message item.
  const ChatPinnedItem({
    required this.messageId,
    required this.authorName,
    required this.sentAt,
    required this.pinnedAt,
    this.pinnedByName,
    this.line,
    this.waitingForKey = false,
  });

  /// The message's id, carried by widget keys and callbacks.
  final String messageId;

  /// The display name of the message's author.
  final String authorName;

  /// When the message was originally sent, in local display time.
  final DateTime sentAt;

  /// When the message was pinned, in local display time.
  final DateTime pinnedAt;

  /// Who pinned the message, or null when the pinner account was deleted.
  final String? pinnedByName;

  /// The decrypted message preview, or null while [waitingForKey] or empty.
  final String? line;

  /// True when the signed-in member does not yet hold the channel key version
  /// that opens this pinned message (for example, a late joiner waiting for a
  /// member to grant the channel key).
  final bool waitingForKey;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatPinnedItem &&
          other.messageId == messageId &&
          other.authorName == authorName &&
          other.sentAt == sentAt &&
          other.pinnedAt == pinnedAt &&
          other.pinnedByName == pinnedByName &&
          other.line == line &&
          other.waitingForKey == waitingForKey;

  @override
  int get hashCode => Object.hash(
    messageId,
    authorName,
    sentAt,
    pinnedAt,
    pinnedByName,
    line,
    waitingForKey,
  );
}
