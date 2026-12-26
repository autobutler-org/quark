import 'dart:convert';

import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// How [PhotoLocationService.change] corrects where photos were taken
/// (#4175). The file on the Quark is never touched.
enum PhotoLocationChange {
  /// Places the photos at a position.
  set('set'),

  /// Takes their location away, though the files still hold GPS.
  remove('remove'),

  /// Drops the correction, so each file's own location applies again.
  revert('revert');

  const PhotoLocationChange(this.apiValue);

  /// The action's name in the request.
  final String apiValue;
}

/// Calls the photo location API (#4175): setting, removing or reverting
/// where photos were taken, kept on the Quark beside each photo.
///
/// Every failure is an [ApiException] carrying the Quark's status: 403 for a
/// photo the account can only read, 404 for one it cannot see.
class PhotoLocationService with AuthenticatedService {
  PhotoLocationService._();
  static final PhotoLocationService instance = PhotoLocationService._();

  /// The most photos one request may carry, the Quark's limit.
  static const int maxPhotos = 1000;

  /// Applies [change] to [photos], at most [maxPhotos] of them. [latitude]
  /// and [longitude] are the position for [PhotoLocationChange.set].
  ///
  /// api: POST /api/v1/photos/location
  static Future<void> change(
    PhotoLocationChange change, {
    required List<({String serial, String relPath})> photos,
    double? latitude,
    double? longitude,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/photos/location'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'action': change.apiValue,
        'latitude': ?latitude,
        'longitude': ?longitude,
        'photos': [
          for (final photo in photos)
            {'serial': photo.serial, 'relPath': photo.relPath},
        ],
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to change the location');
    }
  }
}
