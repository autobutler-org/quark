import 'package:flutter/foundation.dart';

/// Category of a server-originated local Quark system notice in chat (#3566, #5551).
enum ChatSystemNoticeCategory {
  /// Snapshot backup completions, failures, and verification issues.
  backup,

  /// Staged, rolled-back, or failed automatic system updates.
  updates,

  /// Expiring public share link changes.
  sharing,

  /// Shared household calendar updates.
  calendar;

  /// Wire identifier stored by the Quark API.
  String get wireName => name;

  /// Human-readable label shown in notice headers and settings toggles.
  String get displayName => switch (this) {
    ChatSystemNoticeCategory.backup => 'Backups',
    ChatSystemNoticeCategory.updates => 'Updates',
    ChatSystemNoticeCategory.sharing => 'Sharing',
    ChatSystemNoticeCategory.calendar => 'Calendar',
  };

  /// Concise subtitle describing what this category posts into chat.
  String get description => switch (this) {
    ChatSystemNoticeCategory.backup =>
      'Snapshot backup completions, failures, and drive check warnings',
    ChatSystemNoticeCategory.updates =>
      'Staged system updates, rollbacks, and update check failures',
    ChatSystemNoticeCategory.sharing => 'Public share link updates',
    ChatSystemNoticeCategory.calendar => 'Shared household calendar updates',
  };

  /// Parses a category wire string, defaulting to [backup] when unknown.
  static ChatSystemNoticeCategory fromWire(String raw) => switch (raw) {
    'backup' => ChatSystemNoticeCategory.backup,
    'updates' => ChatSystemNoticeCategory.updates,
    'sharing' => ChatSystemNoticeCategory.sharing,
    'calendar' => ChatSystemNoticeCategory.calendar,
    _ => ChatSystemNoticeCategory.backup,
  };
}

/// One server-originated local system notice displayed by
/// `QuarkChatSystemNoticeList` (#3566, #5551).
///
/// System notices live outside `chat_messages` and carry [encrypted] set to
/// `false` so chat renders them distinctly from end-to-end encrypted member
/// messages.
@immutable
class ChatSystemNoticeItem {
  /// Creates a system notice item.
  const ChatSystemNoticeItem({
    required this.id,
    required this.category,
    required this.summary,
    required this.formattedTime,
    this.encrypted = false,
  });

  /// Unique notice id used for deterministic widget keys.
  final String id;

  /// Which local Quark subsystem produced this notice.
  final ChatSystemNoticeCategory category;

  /// Human-readable plain summary of the local event.
  final String summary;

  /// Caller-formatted timestamp shown beside the category header.
  final String formattedTime;

  /// Always `false` for server-originated system notices.
  final bool encrypted;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatSystemNoticeItem &&
          other.id == id &&
          other.category == category &&
          other.summary == summary &&
          other.formattedTime == formattedTime &&
          other.encrypted == encrypted;

  @override
  int get hashCode =>
      Object.hash(id, category, summary, formattedTime, encrypted);
}

/// One eligible named, non-DM, non-anonymous target channel option in
/// `QuarkChatNoticeSettingsForm` (#3566, #5551).
@immutable
class ChatNoticeChannelOption {
  /// Creates a target channel option.
  const ChatNoticeChannelOption({
    required this.id,
    required this.name,
    this.isDefault = false,
  });

  /// Channel id string matching the backend's `channelId`.
  final String id;

  /// Channel name without a leading `#`.
  final String name;

  /// Whether this is the household's default `general` channel.
  final bool isDefault;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatNoticeChannelOption &&
          other.id == id &&
          other.name == name &&
          other.isDefault == isDefault;

  @override
  int get hashCode => Object.hash(id, name, isDefault);
}

/// Per-category toggles for local Quark system notices in chat (#3566, #5551).
@immutable
class ChatNoticeCategoriesData {
  /// Creates the four category flags, all defaulting to `true`.
  const ChatNoticeCategoriesData({
    this.backup = true,
    this.updates = true,
    this.sharing = true,
    this.calendar = true,
  });

  /// Whether snapshot backup notices are posted.
  final bool backup;

  /// Whether system update notices are posted.
  final bool updates;

  /// Whether public share link notices are posted.
  final bool sharing;

  /// Whether shared household calendar notices are posted.
  final bool calendar;

  /// Returns whether [category] is currently enabled.
  bool isEnabled(ChatSystemNoticeCategory category) => switch (category) {
    ChatSystemNoticeCategory.backup => backup,
    ChatSystemNoticeCategory.updates => updates,
    ChatSystemNoticeCategory.sharing => sharing,
    ChatSystemNoticeCategory.calendar => calendar,
  };

  /// Returns a copy with [category] set to [enabled].
  ChatNoticeCategoriesData withCategory(
    ChatSystemNoticeCategory category,
    bool enabled,
  ) => switch (category) {
    ChatSystemNoticeCategory.backup => copyWith(backup: enabled),
    ChatSystemNoticeCategory.updates => copyWith(updates: enabled),
    ChatSystemNoticeCategory.sharing => copyWith(sharing: enabled),
    ChatSystemNoticeCategory.calendar => copyWith(calendar: enabled),
  };

  /// Returns a copy with the specified category flags replaced.
  ChatNoticeCategoriesData copyWith({
    bool? backup,
    bool? updates,
    bool? sharing,
    bool? calendar,
  }) => ChatNoticeCategoriesData(
    backup: backup ?? this.backup,
    updates: updates ?? this.updates,
    sharing: sharing ?? this.sharing,
    calendar: calendar ?? this.calendar,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatNoticeCategoriesData &&
          other.backup == backup &&
          other.updates == updates &&
          other.sharing == sharing &&
          other.calendar == calendar;

  @override
  int get hashCode => Object.hash(backup, updates, sharing, calendar);
}
