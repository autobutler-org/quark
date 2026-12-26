import 'dart:convert';

import 'package:quark/models/chat_keys.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';

/// The chat key routes (#2416): the caller's wrapped identity under
/// `/api/v1/chat/keys/me` and anyone's public keys under
/// `/api/v1/chat/keys/:id`. Recovery's fetch, which has no session, is
/// `AuthService.fetchRecoveryChatKeys`.
///
/// Everything here is ciphertext or public keys; `ChatCrypto` does the crypto.
class ChatKeyService with AuthenticatedService {
  ChatKeyService._();

  /// The one instance, for the [AuthenticatedService] helpers.
  static final ChatKeyService instance = ChatKeyService._();

  /// The signed-in account's wrapped identity, or null when it has none yet.
  ///
  /// [sessionToken] is for a session the app hasn't stored yet: a first
  /// sign-in whose recovery phrase is still on screen.
  ///
  /// api: GET /api/v1/chat/keys/me
  static Future<WrappedChatKeys?> fetchMine({String? sessionToken}) async {
    final response = await instance.authenticatedGet(
      _uri('/me'),
      headers: _bearer(sessionToken),
    );
    if (response.statusCode == 404) return null;
    throwUnlessOk(response, 'fetch chat keys');
    return WrappedChatKeys.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Stores [keys] as the signed-in account's identity, replacing any.
  ///
  /// api: PUT /api/v1/chat/keys/me
  static Future<void> putMine(
    WrappedChatKeys keys, {
    String? sessionToken,
  }) async {
    final response = await instance.authenticatedPut(
      _uri('/me'),
      headers: {'Content-Type': 'application/json', ..._bearer(sessionToken)},
      body: jsonEncode(keys.toJson()),
    );
    throwUnlessOk(response, 'store chat keys');
  }

  /// Account [userId]'s published public keys, or null when it has none yet.
  ///
  /// api: GET /api/v1/chat/keys/{userId}
  static Future<ChatPublicKeys?> fetchForUser(int userId) async {
    final response = await instance.authenticatedGet(_uri('/$userId'));
    if (response.statusCode == 404) return null;
    throwUnlessOk(response, 'fetch chat keys');
    return ChatPublicKeys.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  static Map<String, String> _bearer(String? token) =>
      token == null ? const {} : {'Authorization': 'Bearer $token'};

  /// api: none
  static Uri _uri(String suffix) =>
      apiBaseUri.resolve('$apiBasePath/chat/keys$suffix');
}
