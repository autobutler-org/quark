import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A channel's members after a change, and the event the Quark recorded for
/// it, which the account that made the change signs.
typedef ChatMembersChange = ({
  List<ChatMember> members,
  ChatChannelEvent? event,
});

/// The chat channel routes (#2421, #2422, #2424): listing, creating, renaming
/// and deleting channels, opening a direct message (#2423), reading and changing who is in one, moving the
/// signed-in account's read marker, and who is online (#4636).
///
/// A refusal the Quark words itself, such as "this would leave no one who
/// can manage the channel", reaches the user as written. A name already taken is
/// thrown as its bare 409, for `Errors.chatChannel` to phrase.
class ChatChannelsService with AuthenticatedService {
  ChatChannelsService._();

  /// The one instance, for the [AuthenticatedService] helpers.
  static final ChatChannelsService instance = ChatChannelsService._();

  /// The channels the signed-in account belongs to, `general` first.
  static Future<List<ChatChannel>> listChannels() => _list(all: false);

  /// For an admin: their channels, then every channel they are not in, which
  /// carries an empty set. Anyone else is refused.
  static Future<List<ChatChannel>> listAllChannels() => _list(all: true);

  /// Creates channel [name] with [topic], owned by the signed-in account.
  /// [anonymous] makes it an anonymous channel for good (#2949). [areaId]
  /// optionally places it in an existing household area (#3560).
  ///
  /// api: POST /api/v1/chat/channels
  static Future<ChatChannel> createChannel(
    String name,
    String topic, {
    bool anonymous = false,
    int? areaId,
  }) async {
    final response = await instance.authenticatedPost(
      _uri(''),
      headers: _jsonHeaders,
      body: jsonEncode({
        'name': name,
        'topic': topic,
        if (anonymous) 'anonymous': true,
        'areaId': ?areaId,
      }),
    );
    _checkName(response, 'create a chat channel');
    return ChatChannel.fromJson(_json(response));
  }

  /// Opens the direct message between the signed-in account and [userIds]:
  /// the one these people already have, or a new one. [fromChannelId] is
  /// the direct message people are being added to, which marks a new one as
  /// forked from it.
  ///
  /// api: POST /api/v1/chat/dms
  static Future<ChatChannel> openDirectMessage(
    List<int> userIds, {
    int? fromChannelId,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/chat/dms'),
      headers: _jsonHeaders,
      body: jsonEncode({'userIds': userIds, 'fromChannelId': ?fromChannelId}),
    );
    throwUnlessOk(response, 'open a direct message');
    return ChatChannel.fromJson(_json(response));
  }

  /// Renames channel [channelId] to [name] and sets its [topic].
  /// [slowModeSeconds], when given, sets its slow mode (#4434), 0 for off.
  /// A non-null [hideHistory] also turns hiding earlier messages from new
  /// members on or off (#4426). [areaId] moves the channel into a household
  /// area, and [clearArea] moves it back to ungrouped (#3560).
  ///
  /// api: PATCH /api/v1/chat/channels/{id}
  static Future<ChatChannel> updateChannel(
    int channelId, {
    required String name,
    required String topic,
    int? slowModeSeconds,
    bool? hideHistory,
    int? areaId,
    bool clearArea = false,
    int? areaPosition,
  }) async {
    final response = await instance.authenticatedPatch(
      _uri('/$channelId'),
      headers: _jsonHeaders,
      body: jsonEncode({
        'name': name,
        'topic': topic,
        'slowModeSeconds': ?slowModeSeconds,
        'hideHistory': ?hideHistory,
        'areaId': ?areaId,
        if (clearArea) 'clearArea': true,
        'areaPosition': ?areaPosition,
      }),
    );
    _checkName(response, 'update chat channel $channelId');
    return ChatChannel.fromJson(_json(response));
  }

  /// Sets how many [days] channel [channelId] keeps its messages before the
  /// Quark deletes them for everyone, 0 for forever (#4361), and returns the
  /// channel as it now stands with the `retention_set` event to sign, null
  /// when [days] was already the period.
  ///
  /// api: PUT /api/v1/chat/channels/{id}/retention
  static Future<(ChatChannel, ChatChannelEvent?)> setRetention(
    int channelId,
    int days,
  ) async {
    final response = await instance.authenticatedPut(
      _uri('/$channelId/retention'),
      headers: _jsonHeaders,
      body: jsonEncode({'days': days}),
    );
    throwUnlessOk(response, 'set auto-delete in channel $channelId');
    final json = _json(response);
    final event = json['event'] as Map<String, dynamic>?;
    return (
      ChatChannel.fromJson(json['channel'] as Map<String, dynamic>),
      event == null ? null : ChatChannelEvent.fromJson(event),
    );
  }

  /// Deletes channel [channelId] with its messages and keys.
  ///
  /// api: DELETE /api/v1/chat/channels/{id}
  static Future<void> deleteChannel(int channelId) async {
    final response = await instance.authenticatedDelete(_uri('/$channelId'));
    throwUnlessOk(response, 'delete chat channel $channelId');
  }

  /// Channel [channelId]'s members: accounts, and groups with their accounts.
  ///
  /// api: GET /api/v1/chat/channels/{id}/members
  static Future<List<ChatMember>> listMembers(int channelId) async {
    final response = await instance.authenticatedGet(
      _uri('/$channelId/members'),
    );
    throwUnlessOk(response, 'list members of channel $channelId');
    return _members(response).members;
  }

  /// Gives account [userId] or group [groupId] the set [permissions] on
  /// channel [channelId], replacing its row's.
  ///
  /// api: PUT /api/v1/chat/channels/{id}/members
  static Future<ChatMembersChange> setMember(
    int channelId, {
    int? userId,
    int? groupId,
    required Set<ChatPermission> permissions,
  }) async {
    final response = await instance.authenticatedPut(
      _uri('/$channelId/members'),
      headers: _jsonHeaders,
      body: jsonEncode({
        'userId': ?userId,
        'groupId': ?groupId,
        'permissions': [
          for (final p in ChatPermission.values)
            if (permissions.contains(p)) p.id,
        ],
      }),
    );
    throwUnlessOk(response, 'set a member of channel $channelId');
    return _members(response);
  }

  /// Removes account [userId]'s or group [groupId]'s row from channel
  /// [channelId]. The signed-in account removing its own row leaves.
  ///
  /// api: DELETE /api/v1/chat/channels/{id}/members
  static Future<ChatMembersChange> removeMember(
    int channelId, {
    int? userId,
    int? groupId,
  }) async {
    final response = await instance.authenticatedDelete(
      _uri('/$channelId/members'),
      headers: _jsonHeaders,
      body: jsonEncode({'userId': ?userId, 'groupId': ?groupId}),
    );
    throwUnlessOk(response, 'remove a member of channel $channelId');
    return _members(response);
  }

  /// Renames the pseudonym account [userId], an account id or a pseudonym,
  /// goes by in anonymous channel [channelId] to [alias] (#2949), and returns
  /// the members as they now stand. Needs `manage_members` or an admin. An
  /// alias someone else in the channel has is thrown as its bare 409, for
  /// `Errors.chatAlias` to phrase.
  ///
  /// api: PUT /api/v1/chat/channels/{id}/members/alias
  static Future<List<ChatMember>> setAlias(
    int channelId, {
    required int userId,
    required String alias,
  }) async {
    final response = await instance.authenticatedPut(
      _uri('/$channelId/members/alias'),
      headers: _jsonHeaders,
      body: jsonEncode({'userId': userId, 'alias': alias}),
    );
    _checkName(response, 'set an alias in channel $channelId');
    return _members(response).members;
  }

  /// Moves the signed-in account's read marker in channel [channelId] up to
  /// message [messageId]. The Quark never moves it backward: an id at or
  /// before the marker answers with the marker as it stands.
  ///
  /// api: PUT /api/v1/chat/channels/{id}/read
  static Future<ChatReadMarker> markRead(int channelId, int messageId) async {
    final response = await instance.authenticatedPut(
      _uri('/$channelId/read'),
      headers: _jsonHeaders,
      body: jsonEncode({'messageId': messageId}),
    );
    throwUnlessOk(response, 'mark chat channel $channelId read');
    return ChatReadMarker.fromJson(_json(response));
  }

  /// The ids of the accounts online now that share a channel or direct
  /// message with the signed-in account (#4636), for the first paint and to
  /// catch up after the events socket reconnects. `chat_presence_changed`
  /// keeps it current in between.
  ///
  /// api: GET /api/v1/chat/presence
  static Future<Set<int>> listPresence() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/chat/presence'),
    );
    throwUnlessOk(response, 'list chat presence');
    return {
      for (final id in _json(response)['userIds'] as List? ?? const [])
        (id as num).toInt(),
    };
  }

  /// api: GET /api/v1/chat/channels
  static Future<List<ChatChannel>> _list({required bool all}) async {
    final uri = _uri('');
    final response = await instance.authenticatedGet(
      all ? uri.replace(queryParameters: {'all': '1'}) : uri,
    );
    throwUnlessOk(response, 'list chat channels');
    return [
      for (final c in _json(response)['channels'] as List? ?? const [])
        ChatChannel.fromJson(c as Map<String, dynamic>),
    ];
  }

  static const _jsonHeaders = {'Content-Type': 'application/json'};

  /// api: none
  static Uri _uri(String suffix) =>
      apiBaseUri.resolve('$apiBasePath/chat/channels$suffix');

  static Map<String, dynamic> _json(http.Response response) =>
      jsonDecode(response.body) as Map<String, dynamic>;

  static ChatMembersChange _members(http.Response response) {
    final json = _json(response);
    final event = json['event'];
    return (
      members: [
        for (final m in json['members'] as List? ?? const [])
          ChatMember.fromJson(m as Map<String, dynamic>),
      ],
      event: event is Map<String, dynamic>
          ? ChatChannelEvent.fromJson(event)
          : null,
    );
  }

  /// [throwUnlessOk], but a 409 stays a bare [ApiException] so the
  /// name-taken copy comes from `Errors`.
  static void _checkName(http.Response response, String context) {
    if (response.statusCode == 409) throw ApiException(409, context);
    throwUnlessOk(response, context);
  }
}
