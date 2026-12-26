import 'package:flutter/foundation.dart';

/// Sections of `QuarkChatAdminPanel` (#3555, #5553).
enum ChatAdminTab {
  /// Named channels with member count, storage size, and key-grant health.
  channels,

  /// Bounded metadata activity events across named channels.
  activity,

  /// Active household members and all-channel removal remedies.
  members,
}

/// Household summary totals shown above `QuarkChatAdminPanel` (#3555, #5553).
@immutable
class ChatAdminSummaryData {
  /// Creates household summary totals.
  const ChatAdminSummaryData({
    required this.channelCount,
    required this.totalMessages,
    required this.formattedStorage,
    required this.channelsNeedingAttention,
    this.retentionDays = 90,
  });

  /// Number of named channels on the Quark (direct messages excluded).
  final int channelCount;

  /// Live message count summed across named channels.
  final int totalMessages;

  /// Pre-formatted byte size of ciphertext and attachments across named channels.
  final String formattedStorage;

  /// Number of named channels waiting for a key grant or missing an owner.
  final int channelsNeedingAttention;

  /// Number of days channel metadata events are retained.
  final int retentionDays;
}

/// One named channel's metadata, storage, and key-grant health (#3555, #5553).
@immutable
class ChatAdminChannelHealthItem {
  /// Creates a channel health summary item.
  const ChatAdminChannelHealthItem({
    required this.id,
    required this.name,
    required this.memberCount,
    required this.formattedStorage,
    this.isDefault = false,
    this.isPrivate = false,
    this.isAnonymous = false,
    this.ownerCount = 1,
    this.messageCount = 0,
    this.latestKeyVersion = 0,
    this.membersWithLatestKey = 0,
    this.membersMissingLatestKey = 0,
    this.waitingForKeyHolder = false,
    this.needsOwner = false,
  });

  /// Channel id, used in deterministic test keys.
  final String id;

  /// Channel name without a leading `#`.
  final String name;

  /// Whether this is the built-in default `general` channel.
  final bool isDefault;

  /// Whether `everyone` has no row on this channel.
  final bool isPrivate;

  /// Whether members appear under per-channel pseudonyms (#2949).
  final bool isAnonymous;

  /// Active accounts reached by this channel's membership rows.
  final int memberCount;

  /// Active accounts holding `manage_channel` on this channel.
  final int ownerCount;

  /// Live message count in this channel.
  final int messageCount;

  /// Pre-formatted total storage size (ciphertext + attachments).
  final String formattedStorage;

  /// Current symmetric key version (`0` before any key exists).
  final int latestKeyVersion;

  /// Active readers holding a current grant for [latestKeyVersion].
  final int membersWithLatestKey;

  /// Active readers missing a current grant for [latestKeyVersion].
  final int membersMissingLatestKey;

  /// Whether one or more active readers are waiting for a key holder to share [latestKeyVersion].
  final bool waitingForKeyHolder;

  /// Whether this channel has no active holder of `manage_channel`.
  final bool needsOwner;
}

/// One named-channel metadata event row in `QuarkChatAdminPanel` (#3555, #5553).
@immutable
class ChatAdminActivityItem {
  /// Creates a metadata activity event row.
  const ChatAdminActivityItem({
    required this.id,
    required this.channelName,
    required this.summary,
    required this.timestampLabel,
    this.verified = true,
  });

  /// Event id, used in deterministic test keys.
  final String id;

  /// Named channel where the event occurred, without a leading `#`.
  final String channelName;

  /// Plain-language description of the metadata event.
  final String summary;

  /// Pre-formatted timestamp label.
  final String timestampLabel;

  /// Whether the actor's client attached an Ed25519 signature to this event.
  final bool verified;
}

/// One active household account in `QuarkChatAdminPanel` (#3555, #5553).
@immutable
class ChatAdminMemberItem {
  /// Creates a household member summary row.
  const ChatAdminMemberItem({
    required this.userId,
    required this.username,
    required this.directChannelCount,
  });

  /// Account id, used in deterministic test keys.
  final String userId;

  /// Account username.
  final String username;

  /// Number of non-default named channels where this account holds a direct row.
  final int directChannelCount;
}
