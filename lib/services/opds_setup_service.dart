// cspell:ignore opds OPDS KOReader Kobo opensubsonic subsonic Symfonium Amperfy
import 'dart:convert';

import 'package:quark/models/opds_setup_models.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_secret.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Manages scoped device passwords (`/api/v1/auth/device-passwords`) for the
/// signed-in account, with the setup info that goes with each scope: OPDS
/// reading apps (`/api/v1/opds/info`, #4921) and OpenSubsonic music apps
/// (`/api/v1/opensubsonic/info`, #5424).
class OpdsSetupService with AuthenticatedService {
  OpdsSetupService._();

  /// The shared singleton carrying authenticated request helpers.
  static final OpdsSetupService instance = OpdsSetupService._();

  /// Scope string for OPDS 1.2 book catalog device passwords.
  static const String booksOpdsScope = 'books:opds';

  /// Scope string for OpenSubsonic music library device passwords.
  static const String musicSubsonicScope = 'music:subsonic';

  /// Lists the signed-in account's active device passwords for [scope].
  ///
  /// api: GET /api/v1/auth/device-passwords
  static Future<List<OpdsDevicePassword>> list({
    String scope = booksOpdsScope,
  }) async {
    final uri = apiBaseUri
        .resolve('$apiBasePath/auth/device-passwords')
        .replace(queryParameters: {'scope': scope});
    final response = await instance.authenticatedGet(uri);
    throwUnlessOk(response, 'load device passwords', serverText: false);
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return (body['devicePasswords'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(OpdsDevicePassword.fromJson)
        .toList(growable: false);
  }

  /// Fetches copyable OPDS catalog addresses, the caller's username, and
  /// plain-language setup steps for KOReader, Moon+ Reader, Kobo, and other
  /// reading apps.
  ///
  /// api: GET /api/v1/opds/info
  static Future<OpdsSetupInfo> getInfo() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/opds/info'),
    );
    throwUnlessOk(response, 'load reading app setup info', serverText: false);
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return OpdsSetupInfo.fromJson(body);
  }

  /// Fetches the server addresses, the caller's username, and plain-language
  /// setup steps for Symfonium, Amperfy, and other OpenSubsonic music apps.
  ///
  /// The response names the server address where OPDS names a catalog
  /// address, and is otherwise the same shape.
  ///
  /// api: GET /api/v1/opensubsonic/info
  static Future<OpdsSetupInfo> getMusicInfo() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/opensubsonic/info'),
    );
    throwUnlessOk(response, 'load music app setup info', serverText: false);
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return OpdsSetupInfo.fromJson({
      ...body,
      'catalogPath': body['restPath'] ?? '/rest',
    });
  }

  /// Re-confirms the caller's current Quark [password] by deriving its auth key
  /// and mints a one-time app password for [label] and [scope].
  ///
  /// api: POST /api/v1/auth/device-passwords
  static Future<OpdsCreatedDevicePassword> create({
    required String label,
    required String password,
    String scope = booksOpdsScope,
    Future<String> Function(String username, String password)? resolveAuthKey,
  }) async {
    final username = AppSettings.instance.username;
    if (username == null || username.isEmpty) {
      throw const UnauthorizedException();
    }
    final authKey = resolveAuthKey != null
        ? await resolveAuthKey(username, password)
        : (await AuthSecret.resolve(
            username: username,
            password: password,
            use: AuthSecretUse.reconfirm,
          )).authKey;

    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/auth/device-passwords'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'label': label.trim(),
        'scope': scope,
        'password': authKey,
      }),
    );
    if (response.statusCode == 403 &&
        serverErrorText(response.body, orMessage: true) ==
            'incorrect password') {
      throw const MessageException(Errors.wrongPasswordToConfirm);
    }
    if (response.statusCode == 400) {
      throw const MessageException(Errors.invalidDevicePasswordLabel);
    }
    if (response.statusCode == 409) {
      throw const MessageException(Errors.tooManyDevicePasswords);
    }
    throwUnlessOk(response, 'create a device password', serverText: false);
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return OpdsCreatedDevicePassword.fromJson(body);
  }

  /// Immediately revokes the device password identified by [id].
  ///
  /// api: DELETE /api/v1/auth/device-passwords/{id}
  static Future<void> revoke(int id) async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.resolve('$apiBasePath/auth/device-passwords/$id'),
    );
    throwUnlessOk(response, 'remove a device password', serverText: false);
  }

  /// Immediately revokes all device passwords for [scope].
  ///
  /// api: DELETE /api/v1/auth/device-passwords
  static Future<void> revokeAll({String scope = booksOpdsScope}) async {
    final uri = apiBaseUri
        .resolve('$apiBasePath/auth/device-passwords')
        .replace(queryParameters: {'scope': scope});
    final response = await instance.authenticatedDelete(uri);
    throwUnlessOk(response, 'remove all device passwords', serverText: false);
  }
}
