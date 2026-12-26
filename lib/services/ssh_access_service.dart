import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/ssh_access_status.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The admin-only SSH access API: `/api/v1/ssh` (#2131).
///
/// A 4xx carries the Quark's own hand-written sentence ("that key is already
/// allowed"), so it goes through [throwApiError]. A 5xx carries a diagnostic,
/// so it becomes a bare [ApiException].
class SshAccessService with AuthenticatedService {
  SshAccessService._();
  static final SshAccessService instance = SshAccessService._();

  static const _json = {'Content-Type': 'application/json'};

  /// Whether SSH access can be managed, whether it is on, and the keys.
  ///
  /// api: GET /api/v1/ssh/status
  static Future<SshAccessStatus> getStatus() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/ssh/status'),
    );
    _check(response, 'load SSH access');
    return SshAccessStatus.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Turns SSH access on or off.
  ///
  /// api: PUT /api/v1/ssh/enabled
  static Future<void> setEnabled(bool enabled) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/ssh/enabled'),
      headers: _json,
      body: jsonEncode({'enabled': enabled}),
    );
    _check(response, 'change SSH access');
  }

  /// Allows [key], one public key line, to sign in.
  ///
  /// api: POST /api/v1/ssh/keys
  static Future<void> addKey(String key) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/ssh/keys'),
      headers: _json,
      body: jsonEncode({'key': key}),
    );
    _check(response, 'add the SSH key');
  }

  /// Stops the key with [fingerprint] signing in.
  ///
  /// api: DELETE /api/v1/ssh/keys
  static Future<void> removeKey(String fingerprint) async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.replace(
        path: '$apiBasePath/ssh/keys',
        queryParameters: {'fingerprint': fingerprint},
      ),
    );
    _check(response, 'remove the SSH key');
  }

  static void _check(http.Response response, String context) =>
      throwUnlessOk(response, context, clientErrorsOnly: true);
}
