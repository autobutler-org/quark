import 'package:flutter/foundation.dart';

import 'chat_permission.dart';

/// How much this device trusts another account's chat identity key (#2748).
enum ChatMemberTrustStatus {
  /// The member's identity key has not been verified out of band yet.
  unverified,

  /// The user confirmed the safety number for this member's current key.
  verified,

  /// The Quark served a different identity key than the one pinned locally.
  changed,
}

/// One member of a chat channel as the chat widgets need it: an account, or a
/// group the channel is shared with and the accounts in it.
///
/// The package's own view of a member, so no widget imports the app's model.
/// Callbacks come back out with the [id].
@immutable
class ChatMemberItem {
  /// Creates a member value.
  const ChatMemberItem({
    required this.id,
    required this.name,
    this.isGroup = false,
    this.permissions,
    this.members = const [],
    this.accountName,
    this.label,
    this.isOnline = false,
    this.trustStatus,
  });

  /// The member's id, unique across accounts and groups in one list, and what
  /// callbacks and the avatar builder carry.
  final String id;

  /// The account or group name: the account's nickname when it has one
  /// (#5386), or in an anonymous channel its alias.
  final String name;

  /// The username behind a nickname, or behind an anonymous channel's alias
  /// for a viewer allowed to see it, shown beside [name]. Null shows nothing.
  final String? accountName;

  /// The label the account chose for this chat (#5386), shown under [name];
  /// null shows none.
  final String? label;

  /// Whether the account has Quark open right now (#4636), drawn as a dot
  /// on its avatar with the tooltip and label "Online". Always false for a
  /// group, and for every account in an anonymous channel.
  final bool isOnline;

  /// Whether this is a group, whose [members] can be expanded under it.
  final bool isGroup;

  /// What this member's row lets them do in the channel, shown under the name
  /// as its preset's name, or Custom. Null shows nothing, as for an account
  /// listed under its group.
  final Set<ChatPermission>? permissions;

  /// The accounts in a group, in the order they are shown. Empty for an
  /// account.
  final List<ChatMemberItem> members;

  /// Local identity key verification status for this account (#2748), or null
  /// when verification does not apply (groups, the signed-in account, or
  /// anonymous channels).
  final ChatMemberTrustStatus? trustStatus;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatMemberItem &&
          other.id == id &&
          other.name == name &&
          other.accountName == accountName &&
          other.label == label &&
          other.isGroup == isGroup &&
          other.isOnline == isOnline &&
          other.trustStatus == trustStatus &&
          setEquals(other.permissions, permissions) &&
          listEquals(other.members, members);

  @override
  int get hashCode => Object.hash(
    id,
    name,
    accountName,
    label,
    isGroup,
    isOnline,
    trustStatus,
    Object.hashAllUnordered(permissions ?? const <ChatPermission>{}),
    Object.hashAll(members),
  );
}
