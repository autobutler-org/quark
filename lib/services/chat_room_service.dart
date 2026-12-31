import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:quark/models/chat_room.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Someone took this account out of the room (#6011), so the app may not join
/// it again by itself.
class ChatRoomTakenOut implements Exception {
  /// The Quark refused a rejoin.
  const ChatRoomTakenOut();
}

/// The voice room routes (#5934): who is in which room, joining one and
/// leaving it. The sound itself goes through `ChatRoomMedia`.
///
/// A room that is not there for this account is always an [ApiException] with
/// status 404. Any other refusal reaches the user in the Quark's own words.
class ChatRoomService with AuthenticatedService {
  ChatRoomService._();

  /// The one instance, for the [AuthenticatedService] helpers.
  static final ChatRoomService instance = ChatRoomService._();

  /// The rooms with someone in them, of the channels this account reads, or
  /// null when the Quark says it has no voice rooms (#5970).
  ///
  /// api: GET /api/v1/chat/rooms
  static Future<List<ChatRoom>?> fetchRooms() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/chat/rooms'),
    );
    throwUnlessOk(response, 'fetch voice rooms');
    final body = _json(response);
    // Absent from a Quark older than the field, which has them.
    if (body['available'] == false) return null;
    return [
      for (final room in body['rooms'] as List? ?? const [])
        ChatRoom.fromJson(room as Map<String, dynamic>),
    ];
  }

  /// Who is in [channelId]'s room, with their announcements.
  ///
  /// api: GET /api/v1/chat/channels/{id}/room
  static Future<List<ChatRoomMember>> fetchMembers(int channelId) async {
    final response = await instance.authenticatedGet(_uri(channelId, ''));
    _check(response, 'fetch voice room $channelId');
    return ChatRoomEntry.membersOf(_json(response));
  }

  /// Joins [channelId]'s room as [joinId]. [rejoin] says this account was
  /// just in it. Joining again under the same [joinId] keeps the connection
  /// and replaces the [announcement]. With [rejoin], throws [ChatRoomTakenOut]
  /// when someone took this account out since it joined.
  ///
  /// api: POST /api/v1/chat/channels/{id}/room/join
  static Future<ChatRoomEntry> join(
    int channelId, {
    required Uint8List joinId,
    required Uint8List announcement,
    required bool rejoin,
  }) async {
    final response = await instance.authenticatedPost(
      _uri(channelId, '/join'),
      headers: _jsonHeaders,
      body: jsonEncode({
        'joinId': base64Encode(joinId),
        'announcement': base64Encode(announcement),
        'rejoin': rejoin,
      }),
    );
    if (response.statusCode == 409 &&
        _json(response)['reason'] == 'taken_out') {
      throw const ChatRoomTakenOut();
    }
    _check(response, 'join voice room $channelId');
    return ChatRoomEntry.fromJson(_json(response));
  }

  /// Ends the stay [joinId] in [channelId]'s room. One that already ended
  /// changes nothing.
  ///
  /// api: POST /api/v1/chat/channels/{id}/room/leave
  static Future<void> leave(int channelId, Uint8List joinId) async {
    final response = await instance.authenticatedPost(
      _uri(channelId, '/leave'),
      headers: _jsonHeaders,
      body: jsonEncode({'joinId': base64Encode(joinId)}),
    );
    _check(response, 'leave voice room $channelId');
  }

  /// Takes [userId] out of [channelId]'s room, where they are as [joinId]
  /// (#6011). A stay that already ended changes nothing.
  ///
  /// api: POST /api/v1/chat/channels/{id}/room/remove
  static Future<void> remove(
    int channelId, {
    required int userId,
    required Uint8List joinId,
  }) async {
    final response = await instance.authenticatedPost(
      _uri(channelId, '/remove'),
      headers: _jsonHeaders,
      body: jsonEncode({'userId': userId, 'joinId': base64Encode(joinId)}),
    );
    _check(response, 'take someone out of voice room $channelId');
  }

  static void _check(http.Response response, String context) {
    if (response.statusCode == 404) throw ApiException(404, context);
    throwUnlessOk(response, context);
  }

  static const _jsonHeaders = {'Content-Type': 'application/json'};

  /// api: none
  static Uri _uri(int channelId, String suffix) =>
      apiBaseUri.resolve('$apiBasePath/chat/channels/$channelId/room$suffix');

  static Map<String, dynamic> _json(http.Response response) =>
      jsonDecode(response.body) as Map<String, dynamic>;
}
