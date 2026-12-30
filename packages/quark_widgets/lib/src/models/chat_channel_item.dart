import 'package:flutter/foundation.dart';

import 'chat_permission.dart';
import 'chat_room_person_item.dart';

/// One chat channel as the chat widgets need it: its id, its name, whether
/// it is shared with only some people, and its newest message's text and
/// time.
///
/// The package's own view of a channel, so no widget imports the app's model.
/// Callbacks come back out with the [id].
@immutable
class ChatChannelItem {
  /// Creates a channel value.
  const ChatChannelItem({
    required this.id,
    required this.name,
    this.isPrivate = false,
    this.isDirect = false,
    this.permissions,
    this.unreadCount = 0,
    this.mentionCount = 0,
    this.isOnline = false,
    this.preview,
    this.lastActivity,
    this.areaId,
    this.roomPeople = const [],
  });

  /// The channel's id on the Quark, and what callbacks carry.
  final String id;

  /// The channel's name, shown without a leading `#`.
  final String name;

  /// Whether the channel is shared with only some people rather than with
  /// everyone on the Quark. Private channels show a lock.
  final bool isPrivate;

  /// Whether this is a direct message (#2423), named for the people in it.
  /// Drawn with a person, not a `#`.
  final bool isDirect;

  /// Whether someone else in a direct message has Quark open right now
  /// (#4636), drawn as a dot on its person with the tooltip and label
  /// "Online". Ignored for a channel that is not [isDirect].
  final bool isOnline;

  /// What the signed-in account may do in the channel, shown under its name
  /// as a preset or Custom. Null shows nothing.
  final Set<ChatPermission>? permissions;

  /// Messages from other people since this account last read the channel;
  /// 0 shows nothing.
  final int unreadCount;

  /// How many of those unread messages mention this account; 0 shows
  /// nothing.
  final int mentionCount;

  /// The newest message's text on one line, without its Markdown, drawn
  /// under the name (#4675). The caller opens it; null, as for a channel
  /// whose key has not arrived, draws nothing there.
  final String? preview;

  /// When the newest message was posted, local time, drawn at the row's end
  /// (#4675). Null draws nothing.
  final DateTime? lastActivity;

  /// The id of the household area this channel sits in (#3560), or null when
  /// ungrouped.
  final String? areaId;

  /// Who is in the channel's voice room (#5939), drawn as a small row of
  /// pictures under the name. Empty draws nothing.
  final List<ChatRoomPersonItem> roomPeople;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatChannelItem &&
          other.id == id &&
          other.name == name &&
          other.isPrivate == isPrivate &&
          other.isDirect == isDirect &&
          other.unreadCount == unreadCount &&
          other.mentionCount == mentionCount &&
          other.isOnline == isOnline &&
          other.preview == preview &&
          other.lastActivity == lastActivity &&
          other.areaId == areaId &&
          listEquals(other.roomPeople, roomPeople) &&
          setEquals(other.permissions, permissions);

  @override
  int get hashCode => Object.hash(
    id,
    name,
    isPrivate,
    isDirect,
    unreadCount,
    mentionCount,
    isOnline,
    preview,
    lastActivity,
    areaId,
    Object.hashAll(roomPeople),
    Object.hashAllUnordered(permissions ?? const <ChatPermission>{}),
  );
}
