import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One server-originated local system notice returned by
/// `GET /api/v0/chat/channels/{id}/notices` (#3566, #5551).
///
/// Stored outside `chat_messages` and always served with [encrypted] equal to
/// `false`.
@immutable
class ChatSystemNotice {
  /// Creates a local system notice model.
  const ChatSystemNotice({
    required this.id,
    required this.channelId,
    required this.category,
    required this.summary,
    required this.createdAt,
    this.encrypted = false,
  });

  /// Decodes a `SystemNotice` JSON object from the Quark API.
  factory ChatSystemNotice.fromJson(Map<String, dynamic> json) =>
      ChatSystemNotice(
        id: (json['id'] as num).toInt(),
        channelId: (json['channelId'] as num).toInt(),
        category: ChatSystemNoticeCategory.fromWire(
          json['category'] as String? ?? 'backup',
        ),
        summary: json['summary'] as String? ?? '',
        encrypted: json['encrypted'] as bool? ?? false,
        createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
      );

  /// Database id of the notice row.
  final int id;

  /// Target channel id holding this notice.
  final int channelId;

  /// Local Quark subsystem category (`backup`, `updates`, `sharing`, `calendar`).
  final ChatSystemNoticeCategory category;

  /// Plain human-readable summary of the local event.
  final String summary;

  /// Always `false` for server-originated system notices.
  final bool encrypted;

  /// UTC timestamp when the Quark recorded the notice.
  final DateTime createdAt;
}

/// Household configuration for local Quark system notices in chat returned by
/// `GET /api/v0/chat/notices/settings` and `PUT /api/v0/chat/notices/settings`
/// (#3566, #5551).
@immutable
class ChatSystemNoticeSettings {
  /// Creates household system notice settings.
  const ChatSystemNoticeSettings({
    required this.enabled,
    required this.channelId,
    required this.channelName,
    required this.categories,
    required this.canManage,
  });

  /// Decodes a `SystemNoticeSettings` JSON object from the Quark API.
  factory ChatSystemNoticeSettings.fromJson(Map<String, dynamic> json) {
    final rawCats = json['categories'] as Map<String, dynamic>?;
    return ChatSystemNoticeSettings(
      enabled: json['enabled'] as bool? ?? false,
      channelId: (json['channelId'] as num?)?.toInt() ?? 1,
      channelName: json['channelName'] as String? ?? '',
      categories: ChatNoticeCategoriesData(
        backup: rawCats?['backup'] as bool? ?? true,
        updates: rawCats?['updates'] as bool? ?? true,
        sharing: rawCats?['sharing'] as bool? ?? true,
        calendar: rawCats?['calendar'] as bool? ?? true,
      ),
      canManage: json['canManage'] as bool? ?? false,
    );
  }

  /// Whether local Quark system notices are turned on.
  final bool enabled;

  /// Target named channel id receiving system notices (`general` by default).
  final int channelId;

  /// Target channel's name when visible to the caller.
  final String channelName;

  /// Per-category toggles.
  final ChatNoticeCategoriesData categories;

  /// Whether the caller is an admin permitted to update these settings.
  final bool canManage;

  /// Returns a copy with updated fields.
  ChatSystemNoticeSettings copyWith({
    bool? enabled,
    int? channelId,
    String? channelName,
    ChatNoticeCategoriesData? categories,
    bool? canManage,
  }) => ChatSystemNoticeSettings(
    enabled: enabled ?? this.enabled,
    channelId: channelId ?? this.channelId,
    channelName: channelName ?? this.channelName,
    categories: categories ?? this.categories,
    canManage: canManage ?? this.canManage,
  );
}
