import 'dart:convert';

import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The names people choose for themselves in chat (#5386), kept unencrypted on
/// the Quark as usernames are: the nickname each goes by in every channel but
/// an anonymous one, and the label each has in one channel.
class ChatNamesService with AuthenticatedService {
  ChatNamesService._();

  /// The one instance, for the [AuthenticatedService] helpers.
  static final ChatNamesService instance = ChatNamesService._();

  static const _jsonHeaders = {'Content-Type': 'application/json'};

  /// api: none
  static Uri _uri(String suffix) =>
      apiBaseUri.resolve('$apiBasePath/chat/$suffix');

  /// Every account's nickname, for those that have one. Null from a Quark that
  /// predates nicknames, whose answer is a 404.
  ///
  /// api: GET /api/v1/chat/nicknames
  static Future<List<({int userId, String username, String nickname})>?>
  listNicknames() async {
    final response = await instance.authenticatedGet(_uri('nicknames'));
    if (response.statusCode == 404) return null;
    throwUnlessOk(response, 'list chat nicknames');
    final body = jsonDecode(response.body);
    return [
      if (body case {'nicknames': final List<dynamic> nicknames})
        for (final entry in nicknames)
          if (entry case {
            'userId': final num userId,
            'username': final String username,
            'nickname': final String nickname,
          })
            (userId: userId.toInt(), username: username, nickname: nickname),
    ];
  }

  /// Sets the signed-in account's nickname; a blank one clears it. A 409 is a
  /// bare [ApiException], for `Errors.chatNickname`.
  ///
  /// api: PUT /api/v1/chat/nickname
  static Future<void> setNickname(String nickname) async {
    final response = await instance.authenticatedPut(
      _uri('nickname'),
      headers: _jsonHeaders,
      body: jsonEncode({'nickname': nickname}),
    );
    if (response.statusCode == 409) {
      throw const ApiException(409, 'set chat nickname');
    }
    throwUnlessOk(response, 'set chat nickname');
  }

  /// Clears account [userId]'s nickname, which only an admin may do to
  /// somebody else's.
  ///
  /// api: DELETE /api/v1/chat/nicknames/{userId}
  static Future<void> clearNickname(int userId) async {
    final response = await instance.authenticatedDelete(
      _uri('nicknames/$userId'),
    );
    throwUnlessOk(response, 'clear chat nickname of $userId');
  }

  /// Sets the signed-in account's label in channel [channelId]; a blank one
  /// clears it. An anonymous channel refuses.
  ///
  /// api: PUT /api/v1/chat/channels/{id}/label
  static Future<void> setLabel(int channelId, String label) async {
    final response = await instance.authenticatedPut(
      _uri('channels/$channelId/label'),
      headers: _jsonHeaders,
      body: jsonEncode({'label': label}),
    );
    throwUnlessOk(response, 'set a label in channel $channelId');
  }

  /// Clears account [userId]'s label in channel [channelId]. Needs an admin.
  ///
  /// api: DELETE /api/v1/chat/channels/{id}/labels/{userId}
  static Future<void> clearLabel(int channelId, int userId) async {
    final response = await instance.authenticatedDelete(
      _uri('channels/$channelId/labels/$userId'),
    );
    throwUnlessOk(response, 'clear a label in channel $channelId');
  }
}
