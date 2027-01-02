import 'dart:convert';

import 'package:quark/models/user_invitation.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_secret.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/recovery_phrase.dart';

/// Admin and onboarding HTTP calls for family-member invitations (#4450).
class InvitationsService with AuthenticatedService {
  InvitationsService._();

  /// The singleton instance used for authenticated admin calls.
  static final InvitationsService instance = InvitationsService._();

  static Uri get _baseUri => Uri.parse(apiBaseUrl);

  /// Lists every non-expired pending invitation, newest first. Admin-only.
  ///
  /// api: GET /api/v1/admin/invitations
  static Future<List<UserInvitation>> list() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/admin/invitations'),
    );
    throwUnlessOk(response, 'load pending invitations', genericForbidden: true);
    return (jsonDecode(response.body) as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(UserInvitation.fromJson)
        .toList(growable: false);
  }

  /// Creates a single-use, 7-day invitation for [username]. Admin-only.
  ///
  /// api: POST /api/v1/admin/invitations
  static Future<CreatedInvitation> create({
    required String username,
    List<String>? apps,
    String? landingApp,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/admin/invitations'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'username': username,
        'apps': ?apps,
        'landingApp': ?landingApp,
      }),
    );
    throwUnlessOk(
      response,
      'create an invitation for $username',
      genericForbidden: true,
    );
    return CreatedInvitation.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Cancels the pending invitation with [id]. Admin-only.
  ///
  /// api: DELETE /api/v1/admin/invitations/{id}
  static Future<void> cancel(int id) async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.resolve('$apiBasePath/admin/invitations/$id'),
    );
    throwUnlessOk(response, 'cancel the invitation', genericForbidden: true);
  }

  /// Checks whether [code] is still valid without consuming it. Needs no
  /// session. Throws [MessageException] with [Errors.invitationExpired] when
  /// the Quark answers 404.
  ///
  /// api: POST /api/v1/auth/invitations/check
  static Future<CheckedInvitation> check(String code) async {
    final response = await AuthService.sendNoRedirect(
      'POST',
      _baseUri.resolve('$apiBasePath/auth/invitations/check'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'code': code}),
    );
    if (response.statusCode == 404) {
      throw const MessageException(Errors.invitationExpired);
    }
    throwUnlessOk(response, 'check the invitation', orMessage: true);
    return CheckedInvitation.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Accepts [code] for [username] using [password]: derives the account's
  /// auth key and generates a 16-word recovery phrase on this device, consumes
  /// the single-use invitation, and returns the new session and recovery
  /// phrase (without storing the session until the user saves the phrase).
  ///
  /// api: POST /api/v1/auth/invitations/accept
  static Future<AcceptedInvitation> accept({
    required String code,
    required String username,
    required String password,
  }) async {
    final secret = await AuthSecret.resolve(
      username: username,
      password: password,
      use: AuthSecretUse.newCredential,
      keepKeys: true,
    );
    try {
      final mine = await AuthService.newRecoveryPhrase(secret.salt);
      final Map<String, dynamic> body;
      try {
        final response = await AuthService.sendNoRedirect(
          'POST',
          _baseUri.resolve('$apiBasePath/auth/invitations/accept'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({
            'code': code,
            'authKey': secret.authKey,
            'recoveryKey': mine.keys.authKey,
            'recoveryPhraseWords': recoveryPhraseWords,
          }),
        );
        if (response.statusCode == 404) {
          throw const MessageException(Errors.invitationExpired);
        }
        throwUnlessOk(
          response,
          'finish setting up your account',
          orMessage: true,
        );
        body = jsonDecode(response.body) as Map<String, dynamic>;
      } catch (_) {
        mine.keys.dispose();
        rethrow;
      }

      final token = body['token'] as String;
      final createdUsername = body['username'] as String? ?? username;
      final rawLanding = body['landingApp'];
      final landingApp = rawLanding is String && rawLanding.isNotEmpty
          ? rawLanding
          : null;
      final apps = List<String>.unmodifiable(
        (body['apps'] as List? ?? const []).whereType<String>(),
      );
      await AppSettings.instance.recordKeyedAccount(
        createdUsername,
        auth: true,
        recovery: true,
      );
      await AuthService.unlockKeysForSignIn(
        password: password,
        secret: secret,
        recovery: mine.keys,
        sessionToken: token,
        username: createdUsername,
      );
      return AcceptedInvitation(
        sessionToken: token,
        username: createdUsername,
        recoveryPhrase: mine.phrase,
        apps: apps,
        landingApp: landingApp,
      );
    } finally {
      secret.dispose();
    }
  }
}
