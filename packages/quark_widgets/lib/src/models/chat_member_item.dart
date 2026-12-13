import 'package:flutter/foundation.dart';

import 'chat_permission.dart';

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
    this.isOnline = false,
  });

  /// The member's id, unique across accounts and groups in one list, and what
  /// callbacks and the avatar builder carry.
  final String id;

  /// The account or group name; in an anonymous channel, the account's
  /// alias.
  final String name;

  /// The username behind an anonymous channel's alias, for a viewer allowed
  /// to see it, shown beside the alias. Null shows nothing.
  final String? accountName;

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

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatMemberItem &&
          other.id == id &&
          other.name == name &&
          other.accountName == accountName &&
          other.isGroup == isGroup &&
          other.isOnline == isOnline &&
          setEquals(other.permissions, permissions) &&
          listEquals(other.members, members);

  @override
  int get hashCode => Object.hash(
    id,
    name,
    accountName,
    isGroup,
    isOnline,
    Object.hashAllUnordered(permissions ?? const <ChatPermission>{}),
    Object.hashAll(members),
  );
}
