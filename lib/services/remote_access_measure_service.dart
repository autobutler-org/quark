import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/remote_access_measure.dart';
import 'package:quark/utils/remote_access_measure_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The connection check's calls to the Quark and its saved results (#4469):
/// times a download from `/api/v1/settings/remote-access/measure`, reads the
/// Quark's own network check for an admin, and keeps the last measurement
/// per network on this device.
class RemoteAccessMeasureService with AuthenticatedService {
  RemoteAccessMeasureService._();

  /// The one instance the static methods call through.
  static final RemoteAccessMeasureService instance =
      RemoteAccessMeasureService._();

  static const String _prefsKey = 'remote_access_measure_results';

  /// Downloads [bytes] random bytes from the Quark and times them: how long
  /// until it started answering, and how long the body took. The body is
  /// counted and thrown away as it arrives. After [limit] the download is
  /// stopped and what arrived so far is the result.
  ///
  /// api: GET /api/v1/settings/remote-access/measure
  static Future<MeasureDownload> timeDownload({
    int bytes = RemoteAccessMeasureConfig.downloadBytes,
    Duration limit = RemoteAccessMeasureConfig.downloadLimit,
  }) async {
    final uri = apiBaseUri.resolve(
      '$apiBasePath/settings/remote-access/measure?bytes=$bytes',
    );
    final sent = Stopwatch()..start();
    final response = await instance.authenticatedSend(http.Request('GET', uri));
    final toHeaders = sent.elapsed;
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.stream.drain<void>();
      throw ApiException(response.statusCode, 'Failed to time a download');
    }
    final body = Stopwatch()..start();
    var received = 0;
    // Leaving the loop cancels the stream, which closes the connection.
    await for (final chunk in response.stream) {
      received += chunk.length;
      if (body.elapsed >= limit) break;
    }
    return MeasureDownload(
      bytes: received,
      toHeaders: toHeaders,
      body: body.elapsed,
    );
  }

  /// The Quark's own network check in a few words, run fresh, or null when
  /// it has none. Admin only; takes up to ten seconds.
  ///
  /// api: GET /api/v1/settings/remote-access/paths
  static Future<String?> quarkNetworkCheck() async {
    final uri = apiBaseUri.resolve(
      '$apiBasePath/settings/remote-access/paths?refresh=true',
    );
    final response = await instance.authenticatedGet(uri);
    throwUnlessOk(
      response,
      'Failed to read the remote access paths',
      serverText: false,
    );
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return describeNetworkCheck(json['network'] as Map<String, dynamic>?);
  }

  /// The measurements saved on this device for the active Quark, the last
  /// one per network.
  ///
  /// api: none
  static Future<List<RemoteAccessMeasurement>> loadSaved() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key());
    if (raw == null) return const [];
    try {
      return [
        for (final entry in jsonDecode(raw) as List)
          ?RemoteAccessMeasurement.fromJson(entry as Map<String, dynamic>),
      ];
    } catch (error) {
      debugPrint('[remote_access_measure_service.dart] saved results: $error');
      return const [];
    }
  }

  /// Saves [results] on this device for the active Quark.
  ///
  /// api: none
  static Future<void> save(List<RemoteAccessMeasurement> results) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key(),
      jsonEncode([for (final result in results) result.toJson()]),
    );
  }

  /// Results are kept apart per Quark: a second Quark's home network is not
  /// this one's.
  static String _key() =>
      '$_prefsKey.${AppSettings.instance.activeHostEntry?.hostAddress ?? ''}';
}
