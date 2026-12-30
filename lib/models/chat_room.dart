import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Who is in one channel's voice room, as `GET /chat/rooms` and the
/// `chat_room_changed` event give it (#5934).
@immutable
class ChatRoom {
  /// The [userIds] in [channelId]'s room.
  const ChatRoom({required this.channelId, required this.userIds});

  /// Reads one room of the list, or an event's data.
  factory ChatRoom.fromJson(Map<String, dynamic> json) => ChatRoom(
    channelId: (json['channelId'] as num).toInt(),
    userIds: [
      for (final id in json['userIds'] as List? ?? const [])
        (id as num).toInt(),
    ],
  );

  /// The channel or direct message the room belongs to.
  final int channelId;

  /// The accounts in it, in the order they joined.
  final List<int> userIds;
}

/// One person in a voice room and what their app announced (#5937).
@immutable
class ChatRoomMember {
  /// [userId], in the room as [joinId].
  const ChatRoomMember({
    required this.userId,
    required this.joinId,
    required this.announcement,
  });

  /// Reads one of a room's `members`.
  factory ChatRoomMember.fromJson(Map<String, dynamic> json) => ChatRoomMember(
    userId: (json['userId'] as num).toInt(),
    joinId: base64Decode(json['joinId'] as String),
    announcement: base64Decode(json['announcement'] as String),
  );

  /// The account, as the Quark says it. Only an [announcement] that opens
  /// proves it.
  final int userId;

  /// The random id of this stay.
  final Uint8List joinId;

  /// What `ChatCrypto.sealRoomJoin` made on their device.
  final Uint8List announcement;

  /// The name their sound arrives under. See [identityOf].
  String get identity => identityOf(userId, joinId);

  /// What the Quark calls [userId]'s stay [joinId] in LiveKit (#5935):
  /// `<userId>:<joinId in hex>`.
  static String identityOf(int userId, Uint8List joinId) =>
      '$userId:${joinId.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
}

/// The Quark's answer to joining a voice room (#5934).
@immutable
class ChatRoomEntry {
  /// Lets the app into a room.
  const ChatRoomEntry({
    required this.members,
    required this.canTalk,
    required this.url,
    required this.token,
    this.postMessage = false,
  });

  /// Reads the answer to `POST /chat/channels/{id}/room/join`.
  factory ChatRoomEntry.fromJson(Map<String, dynamic> json) => ChatRoomEntry(
    members: membersOf(json['room'] as Map<String, dynamic>),
    canTalk: json['canTalk'] as bool? ?? false,
    url: json['url'] as String,
    token: json['token'] as String,
    postMessage: json['postMessage'] as bool? ?? false,
  );

  /// Everyone in the room, this account included.
  final List<ChatRoomMember> members;

  /// Whether this account may talk, or only listen.
  final bool canTalk;

  /// Where the room's sound connects, a path on the Quark.
  final String url;

  /// Opens the room's sound for this one join, for a minute.
  final String token;

  /// Whether the app should post the message that says this account is in
  /// voice (#5944). Only ever true in a direct message whose room was empty.
  final bool postMessage;

  /// The members in a room's JSON.
  static List<ChatRoomMember> membersOf(Map<String, dynamic> room) => [
    for (final m in room['members'] as List? ?? const [])
      ChatRoomMember.fromJson(m as Map<String, dynamic>),
  ];
}
