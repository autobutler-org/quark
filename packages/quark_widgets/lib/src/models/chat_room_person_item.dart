import 'package:flutter/foundation.dart';

/// One person in a channel's voice room, as the room widgets need them
/// (#5938).
///
/// There is no field for their mute: a muted person sends nothing that says
/// so, and the app cannot tell them from a quiet one.
@immutable
class ChatRoomPersonItem {
  /// Creates a person called [name].
  const ChatRoomPersonItem({
    required this.id,
    required this.name,
    this.isTalking = false,
    this.unplayableReason,
    this.isYou = false,
  });

  /// The person's account id, unique in the room, which the keys and the
  /// avatar builder carry.
  final String id;

  /// The name shown and read out.
  final String name;

  /// Whether they are talking right now.
  final bool isTalking;

  /// Why their voice cannot be played, as a sentence from the app. Null when
  /// it can.
  final String? unplayableReason;

  /// Whether this is the person looking at it.
  final bool isYou;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatRoomPersonItem &&
          other.id == id &&
          other.name == name &&
          other.isTalking == isTalking &&
          other.unplayableReason == unplayableReason &&
          other.isYou == isYou;

  @override
  int get hashCode => Object.hash(id, name, isTalking, unplayableReason, isYou);
}
