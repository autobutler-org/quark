import 'package:flutter/foundation.dart';

/// One private on-device reminder to come back to a chat message (#5500).
///
/// Persisted strictly in local storage per `(normalizedHost, accountId)` with
/// routing ids and timestamps only — message plaintext, author names, and
/// channel names are never stored here or sent off the device.
@immutable
class ChatMessageReminder {
  /// Creates an on-device message reminder.
  const ChatMessageReminder({
    required this.id,
    required this.channelId,
    required this.messageId,
    required this.remindAt,
    required this.createdAt,
    this.rootId,
  });

  /// Deterministic local identifier for this reminder.
  final String id;

  /// Target channel id containing the message.
  final int channelId;

  /// Target message id to scroll to and highlight when opened.
  final int messageId;

  /// Optional parent message id when [messageId] is a reply in a side
  /// conversation.
  final int? rootId;

  /// UTC timestamp when the reminder comes due.
  final DateTime remindAt;

  /// UTC timestamp when the reminder was created or updated.
  final DateTime createdAt;

  /// Deterministic reminder id for ([channelId], [messageId]).
  static String idFor(int channelId, int messageId) =>
      'r_${channelId}_$messageId';

  /// Whether this reminder is due at or before [now].
  bool isDueAt(DateTime now) => !now.toUtc().isBefore(remindAt.toUtc());

  /// Serializes only ids and UTC timestamps for local storage.
  Map<String, Object?> toJson() => {
    'id': id,
    'channelId': channelId,
    'messageId': messageId,
    if (rootId != null) 'rootId': rootId,
    'remindAt': remindAt.toUtc().toIso8601String(),
    'createdAt': createdAt.toUtc().toIso8601String(),
  };

  /// Parses one stored reminder, returning null if malformed.
  static ChatMessageReminder? tryFromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final id = raw['id'];
    final channelId = raw['channelId'];
    final messageId = raw['messageId'];
    final remindAtRaw = raw['remindAt'];
    final createdAtRaw = raw['createdAt'];
    if (id is! String ||
        id.isEmpty ||
        channelId is! num ||
        messageId is! num ||
        remindAtRaw is! String ||
        createdAtRaw is! String) {
      return null;
    }
    final remindAt = DateTime.tryParse(remindAtRaw)?.toUtc();
    final createdAt = DateTime.tryParse(createdAtRaw)?.toUtc();
    if (remindAt == null || createdAt == null) return null;
    final rootRaw = raw['rootId'];
    if (rootRaw != null && rootRaw is! num) return null;
    return ChatMessageReminder(
      id: id,
      channelId: channelId.toInt(),
      messageId: messageId.toInt(),
      rootId: (rootRaw as num?)?.toInt(),
      remindAt: remindAt,
      createdAt: createdAt,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatMessageReminder &&
          other.id == id &&
          other.channelId == channelId &&
          other.messageId == messageId &&
          other.rootId == rootId &&
          other.remindAt == remindAt &&
          other.createdAt == createdAt;

  @override
  int get hashCode =>
      Object.hash(id, channelId, messageId, rootId, remindAt, createdAt);
}
