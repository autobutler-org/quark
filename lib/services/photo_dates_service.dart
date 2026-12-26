import 'dart:convert';

import 'package:quark/models/photo_date.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/photo_dates.dart';

/// Corrects, shifts and reverts the capture date of photos on the Quark
/// (#4174). The files are never changed: the Quark keeps the correction
/// beside each photo.
///
/// A failure is an [ApiException] carrying the Quark's status: 403 when a
/// photo is one the account can only read.
class PhotoDatesService with AuthenticatedService {
  PhotoDatesService._();
  static final PhotoDatesService instance = PhotoDatesService._();

  /// The most photos one request may carry, the Quark's limit.
  static const int maxPhotos = 5000;

  /// Applies [action] to [photos], at most [maxPhotos] of them; a restore
  /// reads its own list instead.
  ///
  /// api: POST /api/v1/photos/date
  static Future<PhotoDatesResult> adjust(
    List<({String serial, String relPath})> photos,
    PhotoDateAction action,
  ) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/photos/date'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'action': action.kind.apiValue,
        'photos': [
          for (final photo in photos)
            {'serial': photo.serial, 'relPath': photo.relPath},
        ],
        if (action.wallClock case final wall?)
          'takenAt': PhotoDates.rfc3339(wall, action.offsetMinutes ?? 0),
        if (action.shift case final shift?) 'shiftSeconds': shift.inSeconds,
        if (action.kind == PhotoDateActionKind.zone)
          'offsetMinutes': action.offsetMinutes,
        if (action.kind == PhotoDateActionKind.restore)
          'previous': [for (final p in action.previous) p.toJson()],
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to change photo dates');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw Exception('Unexpected photo date response format');
    }
    return PhotoDatesResult.fromJson(decoded);
  }
}
