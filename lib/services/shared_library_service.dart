import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/shared_library.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Calls the household's shared library API (#4181): whether there is one and
/// where, turning it on for a group and off, and moving photos into it and
/// back out.
class SharedLibraryService with AuthenticatedService {
  SharedLibraryService._();
  static final SharedLibraryService instance = SharedLibraryService._();

  /// The most photos one [move] may carry, the Quark's limit.
  static const int maxPhotos = 500;

  static const _jsonHeaders = {'Content-Type': 'application/json'};

  /// The library this account can use. Off both when it is turned off and
  /// when the account isn't in it; anything else that isn't an answer throws.
  ///
  /// api: GET /api/v1/settings/shared-library
  static Future<SharedLibrary> get() async => _library(
    await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/settings/shared-library'),
    ),
  );

  /// Turns the library on for the members of [groupId], everyone on the Quark
  /// for null, or off. Turning it off leaves its photos where they are. The
  /// Quark takes this from an admin only.
  ///
  /// api: PUT /api/v1/settings/shared-library
  static Future<SharedLibrary> set({
    required bool enabled,
    int? groupId,
  }) async => _library(
    await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/settings/shared-library'),
      headers: _jsonHeaders,
      body: jsonEncode({'enabled': enabled, 'groupId': ?groupId}),
    ),
  );

  /// Moves [photos] into the library when [add], or back into this account's
  /// own photos. At most [maxPhotos] at once. The files that belong to a
  /// photo, such as a Live Photo's video, move with it.
  ///
  /// api: POST /api/v1/photos/shared-library
  static Future<SharedLibraryMove> move({
    required bool add,
    required List<({String serial, String relPath})> photos,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/photos/shared-library'),
      headers: _jsonHeaders,
      body: jsonEncode({
        'action': add ? 'add' : 'remove',
        'photos': [
          for (final photo in photos)
            {'serial': photo.serial, 'relPath': photo.relPath},
        ],
      }),
    );
    if (response.statusCode == 404) {
      throw const MessageException(Errors.sharedLibraryOff);
    }
    throwUnlessOk(response, 'move photos', genericForbidden: true);
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    List<Map<String, dynamic>> list(String key) =>
        (json[key] as List? ?? const []).cast<Map<String, dynamic>>();
    return (
      moved: [
        for (final photo in list('moved'))
          (
            serial: photo['serial'] as String? ?? '',
            relPath: photo['relPath'] as String? ?? '',
          ),
      ],
      skipped: [
        for (final photo in list('skipped'))
          (
            serial: photo['serial'] as String? ?? '',
            relPath: photo['relPath'] as String? ?? '',
            reason: photo['reason'] as String? ?? '',
          ),
      ],
    );
  }

  /// Reads an answer about the library, or throws its status.
  static SharedLibrary _library(http.Response response) {
    throwUnlessOk(response, 'shared library', genericForbidden: true);
    return SharedLibrary.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }
}
