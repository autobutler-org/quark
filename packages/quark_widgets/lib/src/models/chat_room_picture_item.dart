import 'package:flutter/foundation.dart';

import 'chat_room_person_item.dart';

/// Someone in a voice room whose camera is on, as the room's pictures need
/// them (#5845).
@immutable
class ChatRoomPictureItem {
  /// Creates the picture of [person].
  const ChatRoomPictureItem({
    required this.person,
    this.isShowing = false,
    this.isOwn = false,
  });

  /// Who it is, and whether they are talking.
  final ChatRoomPersonItem person;

  /// Whether their picture can be seen now. While it can't, because it is on
  /// its way, too large for the connection, or can't be decrypted, their
  /// avatar stands in for it.
  final bool isShowing;

  /// Whether this is the person looking at the screen.
  final bool isOwn;

  @override
  bool operator ==(Object other) =>
      other is ChatRoomPictureItem &&
      other.person == person &&
      other.isShowing == isShowing &&
      other.isOwn == isOwn;

  @override
  int get hashCode => Object.hash(person, isShowing, isOwn);
}
