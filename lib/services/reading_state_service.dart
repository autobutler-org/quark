import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/reading_state.dart';
import 'package:quark/models/reading_stats.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/reading_device_name.dart';

/// The reading API, `/api/v1/reading` (#4847, #4849, #4917): the signed-in
/// reader's place in each book, active reading time per day, reading insights
/// stats, and clearing reading history.
///
/// Every per-book call names the book by its files-relative [relPath] and its
/// drive's serial, null or empty for the internal drive. A refusal throws an
/// [ApiException].
class ReadingStateService with AuthenticatedService {
  ReadingStateService._();
  static final ReadingStateService instance = ReadingStateService._();

  static const _path = '$apiBasePath/reading';
  static const _timePath = '$apiBasePath/reading/time';
  static const _statsPath = '$apiBasePath/reading/stats';
  static const _historyPath = '$apiBasePath/reading/history';

  /// The reader's place in the book at [relPath]; a zero state when they
  /// have never opened it.
  ///
  /// api: GET /api/v1/reading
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
  /// book at [relPath], and returns the state as stored. When
  /// [clientUpdatedAt] is set, the Quark applies last-write-wins semantics and
  /// returns the winning state if a newer place is already stored (#4920).
  ///
  /// api: PUT /api/v1/reading
  static Future<ReadingState> save(
    String relPath, {
    String? serial,
    required String locator,
    required double progress,
    String? deviceName,
    DateTime? clientUpdatedAt,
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
        if (clientUpdatedAt != null)
          'clientUpdatedAt': clientUpdatedAt.toUtc().toIso8601String(),
      }),
    );
    return _parse(response, 'save the reading place');
  }

  /// Lists the reader's started, unfinished books for Continue reading, most
  /// recently read first (#4847, #4911).
  ///
  /// api: GET /api/v1/reading/recent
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

  /// Records [seconds] of active reading time for the book at [relPath] on the
  /// reader's local `YYYY-MM-DD` [day] (#4917, #4918).
  ///
  /// api: POST /api/v1/reading/time
  static Future<RecordedReadingTime> recordTime(
    String relPath, {
    String? serial,
    required String day,
    required int seconds,
    String title = '',
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.replace(path: _timePath),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': relPath,
        if (serial != null && serial.isNotEmpty) 'deviceSerial': serial,
        'day': day,
        'seconds': seconds,
        if (title.isNotEmpty) 'title': title,
      }),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'record reading time');
    }
    final decoded = jsonDecode(response.body);
    return decoded is Map<String, dynamic>
        ? RecordedReadingTime.fromJson(decoded)
        : const RecordedReadingTime();
  }

  /// Fetches the signed-in reader's reading statistics for the inclusive
  /// `YYYY-MM-DD` range `[from, to]` (#4917, #4918).
  ///
  /// api: GET /api/v1/reading/stats
  static Future<ReadingStats> getStats({
    required String from,
    required String to,
  }) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: _statsPath,
        queryParameters: {'from': from, 'to': to},
      ),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load your reading insights');
    }
    final decoded = jsonDecode(response.body);
    return decoded is Map<String, dynamic>
        ? ReadingStats.fromJson(decoded)
        : const ReadingStats();
  }

  /// Deletes all recorded daily reading time rows for the signed-in reader
  /// (#4917, #4918). Reading place, finished status, and annotations are kept.
  ///
  /// api: DELETE /api/v1/reading/history
  static Future<void> clearHistory() async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.replace(path: _historyPath),
    );
    if (response.statusCode != 204 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'clear your reading history');
    }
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
