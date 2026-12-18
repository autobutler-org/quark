import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/reading_state.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/reading_device_name.dart';

/// The reading API, `/api/v0/reading` (#4847, #4849): the signed-in reader's
/// place in one book, kept per account on the Quark so every device opens it
/// in the same place.
///
/// Every call names the book by its files-relative [relPath] and its drive's
/// serial, null or empty for the internal drive. A refusal throws an
/// [ApiException].
class ReadingStateService with AuthenticatedService {
  ReadingStateService._();
  static final ReadingStateService instance = ReadingStateService._();

  static const _path = '/api/v0/reading';

  /// The reader's place in the book at [relPath]; a zero state when they
  /// have never opened it.
  ///
  /// api: GET /api/v0/reading
  static Future<ReadingState> get(String relPath, {String? serial}) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: _path,
        queryParameters: {'relPath': relPath, 'deviceSerial': serial ?? ''},
      ),
    );
    return _parse(response, 'load the reading place');
  }

  /// Saves [locator], [progress] (0 to 1) through the book, and [deviceName]
  /// (resolving this device's name when omitted) as the reader's place in the
  /// book at [relPath], and returns the state as stored.
  ///
  /// api: PUT /api/v0/reading
  static Future<ReadingState> save(
    String relPath, {
    String? serial,
    required String locator,
    required double progress,
    String? deviceName,
  }) async {
    final resolvedDeviceName = trimReadingDeviceName(
      deviceName ?? await readingDeviceName(),
    );
    final response = await instance.authenticatedPut(
      apiBaseUri.replace(path: _path),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': relPath,
        'deviceSerial': serial ?? '',
        'locator': locator,
        'progress': progress,
        'deviceName': resolvedDeviceName,
      }),
    );
    return _parse(response, 'save the reading place');
  }

  /// Lists the reader's started, unfinished books for Continue reading, most
  /// recently read first (#4847, #4911).
  ///
  /// api: GET /api/v0/reading/recent
  static Future<List<RecentReading>> listRecent({int? limit}) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: '$_path/recent',
        queryParameters: limit == null ? null : {'limit': '$limit'},
      ),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load recently read books');
    }
    final decoded = jsonDecode(response.body);
    return [
      for (final json
          in (decoded is List ? decoded : const <Object?>[])
              .whereType<Map<String, dynamic>>())
        RecentReading.fromJson(json),
    ];
  }

  static ReadingState _parse(http.Response response, String context) {
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, context);
    }
    final decoded = jsonDecode(response.body);
    return decoded is Map<String, dynamic>
        ? ReadingState.fromJson(decoded)
        : const ReadingState();
  }
}
