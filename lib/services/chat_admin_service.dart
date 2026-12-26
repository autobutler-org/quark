import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/chat_admin.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';

/// Household chat admin endpoints (#3555, #5552, #5553): named-channel storage
/// and key-health overview, bounded 90-day activity record, channel ownership
/// handover, and multi-channel member removal.
class ChatAdminService with AuthenticatedService {
  ChatAdminService._();

  /// Shared instance for [AuthenticatedService] request helpers.
  static final ChatAdminService instance = ChatAdminService._();

  static const _jsonHeaders = {'Content-Type': 'application/json'};

  /// Fetches named-channel metadata, aggregate storage, key-grant health, and
  /// active household members.
  ///
  /// api: GET /api/v1/chat/admin/overview
  static Future<ChatAdminOverview> getOverview() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/chat/admin/overview'),
    );
    throwUnlessOk(
      response,
      'load household chat overview',
      clientErrorsOnly: true,
    );
    return ChatAdminOverview.fromJson(_json(response));
  }

  /// Pages recent named-channel metadata events newest first.
  ///
  /// api: GET /api/v1/chat/admin/events
  static Future<ChatAdminEventsPage> listEvents({
    int? before,
    int limit = 50,
  }) async {
    final query = <String, String>{
      'limit': '$limit',
      if (before != null && before > 0) 'before': '$before',
    };
    final uri = apiBaseUri
        .resolve('$apiBasePath/chat/admin/events')
        .replace(queryParameters: query);
    final response = await instance.authenticatedGet(uri);
    throwUnlessOk(
      response,
      'load household chat events',
      clientErrorsOnly: true,
    );
    return ChatAdminEventsPage.fromJson(_json(response));
  }

  /// Grants full Owner permissions on named channel [channelId] to active
  /// account [userId], recording a visible channel event.
  ///
  /// api: POST /api/v1/chat/admin/channels/{id}/transfer-ownership
  static Future<ChatAdminTransferOwnershipResult> transferChannelOwnership(
    int channelId, {
    required int userId,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve(
        '$apiBasePath/chat/admin/channels/$channelId/transfer-ownership',
      ),
      headers: _jsonHeaders,
      body: jsonEncode({'userId': userId}),
    );
    throwUnlessOk(
      response,
      'transfer ownership of chat channel $channelId',
      clientErrorsOnly: true,
    );
    return ChatAdminTransferOwnershipResult.fromJson(_json(response));
  }

  /// Removes [userId]'s direct membership rows across all non-default named
  /// channels, optionally handing sole-owner channels to
  /// [transferOwnershipToUserId] first.
  ///
  /// api: POST /api/v1/chat/admin/users/{userId}/remove-from-channels
  static Future<ChatAdminRemoveUserResult> removeUserFromChannels(
    int userId, {
    int? transferOwnershipToUserId,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve(
        '$apiBasePath/chat/admin/users/$userId/remove-from-channels',
      ),
      headers: _jsonHeaders,
      body: jsonEncode({
        'transferOwnershipToUserId': ?transferOwnershipToUserId,
      }),
    );
    throwUnlessOk(
      response,
      'remove user $userId from chat channels',
      clientErrorsOnly: true,
    );
    return ChatAdminRemoveUserResult.fromJson(_json(response));
  }

  static Map<String, dynamic> _json(http.Response response) =>
      jsonDecode(response.body) as Map<String, dynamic>;
}
