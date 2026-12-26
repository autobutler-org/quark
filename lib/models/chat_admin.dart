import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One named channel's metadata, aggregate storage, and key-grant health from
/// `GET /api/v1/chat/admin/overview` (#3555, #5553).
@immutable
class ChatAdminChannelOverview {
  /// Creates a named channel overview entry.
  const ChatAdminChannelOverview({
    required this.id,
    required this.name,
    required this.isDefault,
    required this.isPrivate,
    required this.anonymous,
    required this.createdAt,
    required this.memberCount,
    required this.ownerCount,
    required this.messageCount,
    required this.ciphertextBytes,
    required this.attachmentBytes,
    required this.totalBytes,
    required this.latestKeyVersion,
    required this.membersWithLatestKey,
    required this.membersMissingLatestKey,
    required this.waitingForKeyHolder,
    required this.needsOwner,
  });

  /// Decodes a JSON channel entry from `GET /api/v1/chat/admin/overview`.
  factory ChatAdminChannelOverview.fromJson(Map<String, dynamic> json) =>
      ChatAdminChannelOverview(
        id: (json['id'] as num).toInt(),
        name: json['name'] as String? ?? '',
        isDefault: json['isDefault'] as bool? ?? false,
        isPrivate: json['isPrivate'] as bool? ?? false,
        anonymous: json['anonymous'] as bool? ?? false,
        createdAt:
            DateTime.tryParse(json['createdAt'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        memberCount: (json['memberCount'] as num?)?.toInt() ?? 0,
        ownerCount: (json['ownerCount'] as num?)?.toInt() ?? 0,
        messageCount: (json['messageCount'] as num?)?.toInt() ?? 0,
        ciphertextBytes: (json['ciphertextBytes'] as num?)?.toInt() ?? 0,
        attachmentBytes: (json['attachmentBytes'] as num?)?.toInt() ?? 0,
        totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
        latestKeyVersion: (json['latestKeyVersion'] as num?)?.toInt() ?? 0,
        membersWithLatestKey:
            (json['membersWithLatestKey'] as num?)?.toInt() ?? 0,
        membersMissingLatestKey:
            (json['membersMissingLatestKey'] as num?)?.toInt() ?? 0,
        waitingForKeyHolder: json['waitingForKeyHolder'] as bool? ?? false,
        needsOwner: json['needsOwner'] as bool? ?? false,
      );

  /// Channel id.
  final int id;

  /// Channel name.
  final String name;

  /// Whether this is the default `general` channel.
  final bool isDefault;

  /// Whether `everyone` has no row on this channel.
  final bool isPrivate;

  /// Whether members appear under per-channel pseudonyms (#2949).
  final bool anonymous;

  /// When the channel was created.
  final DateTime createdAt;

  /// Active accounts reached by this channel's membership rows.
  final int memberCount;

  /// Active accounts holding `manage_channel`.
  final int ownerCount;

  /// Live message count.
  final int messageCount;

  /// Total message ciphertext bytes.
  final int ciphertextBytes;

  /// Total encrypted attachment bytes.
  final int attachmentBytes;

  /// Combined ciphertext and attachment bytes.
  final int totalBytes;

  /// Latest channel key version (`0` before any key exists).
  final int latestKeyVersion;

  /// Active readers holding a current grant for [latestKeyVersion].
  final int membersWithLatestKey;

  /// Active readers missing a current grant for [latestKeyVersion].
  final int membersMissingLatestKey;

  /// Whether one or more active readers are waiting for a key holder.
  final bool waitingForKeyHolder;

  /// Whether a non-default channel has zero active `manage_channel` holders.
  final bool needsOwner;
}

/// One active household account from `GET /api/v1/chat/admin/overview` (#5553).
@immutable
class ChatAdminMemberOverview {
  /// Creates an active member overview entry.
  const ChatAdminMemberOverview({
    required this.userId,
    required this.username,
    required this.directChannelCount,
  });

  /// Decodes a JSON member entry from `GET /api/v1/chat/admin/overview`.
  factory ChatAdminMemberOverview.fromJson(Map<String, dynamic> json) =>
      ChatAdminMemberOverview(
        userId: (json['userId'] as num).toInt(),
        username: json['username'] as String? ?? '',
        directChannelCount: (json['directChannelCount'] as num?)?.toInt() ?? 0,
      );

  /// Account id.
  final int userId;

  /// Account username.
  final String username;

  /// Number of non-default named channels where this account holds a direct row.
  final int directChannelCount;
}

/// Household chat admin overview from `GET /api/v1/chat/admin/overview` (#5553).
@immutable
class ChatAdminOverview {
  /// Creates a household chat admin overview.
  const ChatAdminOverview({
    required this.channelCount,
    required this.totalMessages,
    required this.totalStorageBytes,
    required this.channelsNeedingAttention,
    required this.channels,
    required this.members,
  });

  /// Decodes `GET /api/v1/chat/admin/overview`.
  factory ChatAdminOverview.fromJson(Map<String, dynamic> json) =>
      ChatAdminOverview(
        channelCount: (json['channelCount'] as num?)?.toInt() ?? 0,
        totalMessages: (json['totalMessages'] as num?)?.toInt() ?? 0,
        totalStorageBytes: (json['totalStorageBytes'] as num?)?.toInt() ?? 0,
        channelsNeedingAttention:
            (json['channelsNeedingAttention'] as num?)?.toInt() ?? 0,
        channels: [
          for (final item in json['channels'] as List? ?? const [])
            ChatAdminChannelOverview.fromJson(item as Map<String, dynamic>),
        ],
        members: [
          for (final item in json['members'] as List? ?? const [])
            ChatAdminMemberOverview.fromJson(item as Map<String, dynamic>),
        ],
      );

  /// Count of named channels (direct messages excluded).
  final int channelCount;

  /// Live message count across named channels.
  final int totalMessages;

  /// Total storage bytes across named channels.
  final int totalStorageBytes;

  /// Count of named channels needing key grants or an owner.
  final int channelsNeedingAttention;

  /// Named channels in display order.
  final List<ChatAdminChannelOverview> channels;

  /// Active household accounts in alphabetical order.
  final List<ChatAdminMemberOverview> members;
}

/// One named-channel metadata event from `GET /api/v1/chat/admin/events` (#5553).
@immutable
class ChatAdminEvent {
  /// Creates an admin event entry.
  const ChatAdminEvent({
    required this.id,
    required this.channelId,
    required this.channelName,
    required this.kind,
    required this.actorId,
    required this.actorName,
    required this.payload,
    required this.verified,
    required this.createdAt,
  });

  /// Decodes one event from `GET /api/v1/chat/admin/events`.
  factory ChatAdminEvent.fromJson(Map<String, dynamic> json) => ChatAdminEvent(
    id: (json['id'] as num).toInt(),
    channelId: (json['channelId'] as num).toInt(),
    channelName: json['channelName'] as String? ?? '',
    kind: json['kind'] as String? ?? '',
    actorId: (json['actorId'] as num?)?.toInt(),
    actorName: json['actorName'] as String? ?? '',
    payload: json['payload'] as String? ?? '{}',
    verified: json['verified'] as bool? ?? false,
    createdAt:
        DateTime.tryParse(json['createdAt'] as String? ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
  );

  /// Event id.
  final int id;

  /// Channel id.
  final int channelId;

  /// Named channel name.
  final String channelName;

  /// Event kind (`member_set`, `member_removed`, `key_created`, `retention_set`).
  final String kind;

  /// Actor account id, or null/0 when redacted on an anonymous channel or deleted.
  final int? actorId;

  /// Actor username, or empty when redacted on an anonymous channel or deleted.
  final String actorName;

  /// Canonical JSON payload string covered by the event signature.
  final String payload;

  /// Whether a client Ed25519 signature is stored on this event.
  final bool verified;

  /// When the event was recorded.
  final DateTime createdAt;

  /// Plain-language summary of this metadata event without exposing anonymous
  /// actor identities.
  String describeSummary() {
    Map<String, dynamic> decoded = const {};
    try {
      final raw = jsonDecode(payload);
      if (raw is Map<String, dynamic>) decoded = raw;
    } catch (_) {}

    final actorPrefix = actorName.trim().isEmpty ? '' : '${actorName.trim()} ';
    switch (kind) {
      case 'member_set':
        final target = (decoded['name'] as String?)?.trim();
        final permNames = {
          for (final p in decoded['permissions'] as List? ?? const [])
            if (p is String) p,
        };
        final perms = {
          for (final p in ChatPermission.values)
            if (permNames.contains(p.id)) p,
        };
        final roleLabel = ChatPermissionPreset.labelOf(perms);
        final who = (target == null || target.isEmpty) ? 'a member' : target;
        return actorPrefix.isEmpty
            ? 'Set $who to $roleLabel'
            : '${actorPrefix}set $who to $roleLabel';
      case 'member_removed':
        final target = (decoded['name'] as String?)?.trim();
        final who = (target == null || target.isEmpty) ? 'a member' : target;
        return actorPrefix.isEmpty
            ? 'Removed $who'
            : '${actorPrefix}removed $who';
      case 'key_created':
        final version = (decoded['version'] as num?)?.toInt();
        final vLabel = version == null ? 'a channel key' : 'key v$version';
        return actorPrefix.isEmpty
            ? 'Created $vLabel'
            : '${actorPrefix}created $vLabel';
      case 'retention_set':
        final days = (decoded['days'] as num?)?.toInt() ?? 0;
        final period = days <= 0 ? 'off' : (days == 1 ? '1 day' : '$days days');
        return actorPrefix.isEmpty
            ? 'Set auto-delete to $period'
            : '${actorPrefix}set auto-delete to $period';
      default:
        return actorPrefix.isEmpty ? kind : '$actorPrefix$kind';
    }
  }
}

/// One page of events from `GET /api/v1/chat/admin/events` (#5553).
@immutable
class ChatAdminEventsPage {
  /// Creates a page of admin events.
  const ChatAdminEventsPage({
    required this.events,
    required this.retentionDays,
    this.nextBefore,
  });

  /// Decodes `GET /api/v1/chat/admin/events`.
  factory ChatAdminEventsPage.fromJson(Map<String, dynamic> json) {
    final next = (json['nextBefore'] as num?)?.toInt();
    return ChatAdminEventsPage(
      events: [
        for (final item in json['events'] as List? ?? const [])
          ChatAdminEvent.fromJson(item as Map<String, dynamic>),
      ],
      nextBefore: next == null || next <= 0 ? null : next,
      retentionDays: (json['retentionDays'] as num?)?.toInt() ?? 90,
    );
  }

  /// Events in this page, newest first.
  final List<ChatAdminEvent> events;

  /// Cursor for the next older page, or null on the final page.
  final int? nextBefore;

  /// Retention window in days (`90`).
  final int retentionDays;
}

/// Result of `POST /api/v1/chat/admin/channels/{id}/transfer-ownership` (#5553).
@immutable
class ChatAdminTransferOwnershipResult {
  /// Creates an ownership transfer result.
  const ChatAdminTransferOwnershipResult({
    required this.channelId,
    required this.userId,
  });

  /// Decodes `POST /api/v1/chat/admin/channels/{id}/transfer-ownership`.
  factory ChatAdminTransferOwnershipResult.fromJson(
    Map<String, dynamic> json,
  ) => ChatAdminTransferOwnershipResult(
    channelId: (json['channelId'] as num).toInt(),
    userId: (json['userId'] as num).toInt(),
  );

  /// Channel whose ownership was updated.
  final int channelId;

  /// Active account granted full Owner permissions.
  final int userId;
}

/// Result of `POST /api/v1/chat/admin/users/{userId}/remove-from-channels` (#5553).
@immutable
class ChatAdminRemoveUserResult {
  /// Creates a multi-channel removal result.
  const ChatAdminRemoveUserResult({
    required this.removedChannelIds,
    required this.transferredChannelIds,
  });

  /// Decodes `POST /api/v1/chat/admin/users/{userId}/remove-from-channels`.
  factory ChatAdminRemoveUserResult.fromJson(Map<String, dynamic> json) =>
      ChatAdminRemoveUserResult(
        removedChannelIds: [
          for (final id in json['removedChannelIds'] as List? ?? const [])
            (id as num).toInt(),
        ],
        transferredChannelIds: [
          for (final id in json['transferredChannelIds'] as List? ?? const [])
            (id as num).toInt(),
        ],
      );

  /// Non-default named channels from which the account was removed.
  final List<int> removedChannelIds;

  /// Channels where ownership was handed over before removing the account.
  final List<int> transferredChannelIds;
}
