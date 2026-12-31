import 'dart:convert';

import 'package:quark/models/offsite_backup.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_secret.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/local_time_zone.dart';

/// The Quark's off-site copy (#5387): the locked backup it keeps in a bucket
/// the household chose. Every call is admin-only on the Quark.
class OffsiteBackupService {
  OffsiteBackupService._();

  static const _path = '$apiBasePath/storage/offsite';

  /// Where the off-site copy goes and how the last one went.
  ///
  /// api: GET /api/v1/storage/offsite
  static Future<OffsiteBackupStatus> getStatus() async {
    final response = await StorageService.instance.authenticatedGet(
      apiBaseUri.resolve(_path),
    );
    throwUnlessOk(response, 'read the off-site copy', clientErrorsOnly: true);
    return OffsiteBackupStatus.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Sets up or changes the off-site copy, re-confirmed with the admin's
  /// login [password]. The Quark signs in to the bucket before it answers,
  /// which can take most of a minute. A 4xx whose body carries `error` is a
  /// [MessageException] with a sentence written for the admin.
  ///
  /// api: PUT /api/v1/storage/offsite
  static Future<OffsiteBackupStatus> save(
    OffsiteBackupSettings settings, {
    required String password,
  }) async {
    final authKey = await _reconfirm(password);
    final response = await StorageService.instance.authenticatedPut(
      apiBaseUri.resolve(_path),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(
        settings.toJson(password: authKey, timeZone: await householdTimeZone()),
      ),
    );
    throwUnlessOk(response, 'set up the off-site copy', clientErrorsOnly: true);
    return OffsiteBackupStatus.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Turns the off-site copy off, re-confirmed with the admin's login
  /// [password]. The Quark forgets the bucket and its keys; what is already
  /// in the bucket stays there. A refusal throws as [save]'s does.
  ///
  /// api: DELETE /api/v1/storage/offsite
  static Future<void> remove({required String password}) async {
    final response = await StorageService.instance.authenticatedDelete(
      apiBaseUri.resolve(_path),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'password': await _reconfirm(password)}),
    );
    throwUnlessOk(
      response,
      'turn off the off-site copy',
      clientErrorsOnly: true,
    );
  }

  /// Starts a copy now, whatever the schedule says.
  ///
  /// api: POST /api/v1/storage/offsite/backup
  static Future<void> backUpNow() async {
    final response = await StorageService.instance.authenticatedPost(
      apiBaseUri.resolve('$_path/backup'),
    );
    throwUnlessOk(response, 'start the off-site copy', clientErrorsOnly: true);
  }

  /// The auth key that proves the signed-in admin's login [password] again.
  static Future<String> _reconfirm(String password) async {
    final username = AppSettings.instance.username;
    if (username == null) throw const UnauthorizedException();
    final secret = await AuthSecret.resolve(
      username: username,
      password: password,
      use: AuthSecretUse.reconfirm,
    );
    return secret.authKey;
  }
}
