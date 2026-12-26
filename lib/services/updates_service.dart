import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/update_status.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The admin-only automatic updates API: `/api/v1/updates/*` (#3113).
///
/// A 4xx carries the Quark's own plain-language sentence (such as "Quark is
/// already checking for updates." on 409), so it goes through
/// [throwUnlessOk] with `clientErrorsOnly: true`. A 5xx carries a diagnostic
/// and becomes a bare [ApiException].
class UpdatesService with AuthenticatedService {
  UpdatesService._();
  static final UpdatesService instance = UpdatesService._();

  static const _json = {'Content-Type': 'application/json'};

  /// Fetches automatic update availability, saved settings, staged or
  /// rolled-back versions, failure backoff timing, and plain-language status.
  ///
  /// api: GET /api/v1/updates/status
  static Future<UpdateStatus> getStatus() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/updates/status'),
    );
    _check(response, 'load update status');
    return UpdateStatus.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Turns automatic updates on or off and optionally sets the local
  /// [quietHour] (0–23), returning the updated status.
  ///
  /// api: PUT /api/v1/updates/settings
  static Future<UpdateStatus> updateSettings({
    required bool enabled,
    int? quietHour,
  }) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/updates/settings'),
      headers: _json,
      body: jsonEncode({'enabled': enabled, 'quietHour': ?quietHour}),
    );
    _check(response, 'save your update settings');
    return UpdateStatus.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Queues a manual update check through the same busy-aware path used by
  /// scheduled automatic updates, returning the created job id.
  ///
  /// api: POST /api/v1/updates/check
  static Future<int> triggerCheck() async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/updates/check'),
    );
    _check(response, 'check for updates');
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return (decoded['jobId'] as num?)?.toInt() ?? 0;
  }

  /// Restarts the whole device so a staged update finishes installing. The
  /// Quark accepts, then goes away for a few minutes.
  ///
  /// api: POST /api/v1/updates/restart-device
  static Future<void> restartDevice() async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/updates/restart-device'),
    );
    _check(response, 'restart the device');
  }

  static void _check(http.Response response, String context) =>
      throwUnlessOk(response, context, clientErrorsOnly: true);
}
