import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/auth_session.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// A code from [SessionsService.createConnectCode] and what comes with it.
typedef ConnectCode = ({
  String code,
  Duration expiresIn,
  List<String> hosts,
  String? certificateSha256,
});

/// The session-management API: `/api/v1/auth/sessions` (#1663).
///
/// The Quark's `error` on these routes is a Go error's text, not copy written
/// for a user, so a failure is always a bare [ApiException].
class SessionsService with AuthenticatedService {
  SessionsService._();

  /// The one instance, which carries the auth headers.
  static final SessionsService instance = SessionsService._();

  /// The account's active sessions, with the one in use marked current.
  ///
  /// api: GET /api/v1/auth/sessions
  static Future<List<AuthSession>> list() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/auth/sessions'),
    );
    _check(response, 'load sessions');
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return (body['sessions'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(AuthSession.fromJson)
        .toList(growable: false);
  }

  /// Signs out the session with [id].
  ///
  /// api: DELETE /api/v1/auth/sessions/{id}
  static Future<void> revoke(String id) async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.resolve(
        '$apiBasePath/auth/sessions/${Uri.encodeComponent(id)}',
      ),
    );
    _check(response, 'revoke the session');
  }

  /// Signs out every session of the account except the one in use.
  ///
  /// api: DELETE /api/v1/auth/sessions
  static Future<void> revokeOthers() async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.resolve('$apiBasePath/auth/sessions'),
    );
    _check(response, 'revoke the other sessions');
  }

  /// Signs in the screen showing [code], such as a photo frame, with a
  /// view-only sign-in of this account (#3435). The screen collects it
  /// within a few seconds, and it is listed beside this account's other
  /// sessions.
  ///
  /// A code the Quark no longer holds, because it ran out or was already
  /// used, throws [MessageException] with [Errors.displayCodeExpired].
  ///
  /// With [unlock] it instead unlocks a screen already signed in, so it can
  /// change album or sign out (#4722). The Quark refuses a code that was not
  /// asked for as what [unlock] says, the same as one that ran out.
  ///
  /// api: POST /api/v1/auth/display-sign-in/approve
  static Future<void> approveDisplaySignIn(
    String code, {
    bool unlock = false,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/auth/display-sign-in/approve'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'code': code, if (unlock) 'unlock': true}),
    );
    if (response.statusCode == 404) {
      throw const MessageException(Errors.displayCodeExpired);
    }
    _check(response, 'approve the screen');
  }

  /// Makes a one-time code that signs a phone in as this account (#2345),
  /// with what the phone needs to reach this Quark: the hosts it answers on
  /// at home, best first, and the SHA-256 of its certificate, null on plain
  /// HTTP. The code works once and lasts [ConnectCode.expiresIn].
  ///
  /// api: POST /api/v1/auth/connect-code
  static Future<ConnectCode> createConnectCode() async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/auth/connect-code'),
    );
    _check(response, 'make a connect code');
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return (
      code: body['code'] as String,
      expiresIn: Duration(seconds: (body['expiresIn'] as num).toInt()),
      hosts: (body['hosts'] as List? ?? const []).whereType<String>().toList(),
      certificateSha256: body['certificateSha256'] as String?,
    );
  }

  static void _check(http.Response response, String context) =>
      throwUnlessOk(response, context, serverText: false);
}
