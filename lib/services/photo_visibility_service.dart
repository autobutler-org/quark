import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_secret.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Calls the photo marks API (#3499): archiving photos, moving them into the
/// private collection and out again, and opening and closing that
/// collection on this session with the account's password.
///
/// Every failure is an [ApiException] carrying the Quark's status, which
/// `Errors.photoMark` and `Errors.privateUnlock` word: 403 on a mark is the
/// private collection being locked, on an unlock a wrong password.
class PhotoVisibilityService with AuthenticatedService {
  PhotoVisibilityService._();
  static final PhotoVisibilityService instance = PhotoVisibilityService._();

  /// The most photos one mark request may carry, the Quark's limit.
  static const int maxPhotos = 1000;

  /// api: none
  static Uri _apiUri(String path) => apiBaseUri.resolve('$apiBasePath$path');

  /// Adds [mark] to [photos] when [marked], or takes it off, for the
  /// signed-in account alone. At most [maxPhotos] at once.
  ///
  /// api: POST /api/v1/photos/visibility
  static Future<void> mark(
    PhotoMark mark, {
    required bool marked,
    required List<({String serial, String relPath})> photos,
  }) async {
    final response = await instance.authenticatedPost(
      _apiUri('/photos/visibility'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'state': mark.apiValue,
        'marked': marked,
        'photos': [
          for (final photo in photos)
            {'serial': photo.serial, 'relPath': photo.relPath},
        ],
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to mark photos');
    }
  }

  /// Whether the private collection is open on this session.
  ///
  /// api: GET /api/v1/photos/private
  static Future<PrivateCollectionStatus> privateStatus() async =>
      _status(await instance.authenticatedGet(_apiUri('/photos/private')));

  /// Opens the private collection on this session for a while, after the
  /// Quark re-checks [password]. The password never leaves the app: the auth
  /// key sign-in would send stands in for it ([AuthSecret]).
  ///
  /// api: POST /api/v1/photos/private/unlock
  static Future<PrivateCollectionStatus> unlock(String password) async {
    final username =
        AppSettings.instance.username ??
        (await AuthService.checkStatus()).username;
    if (username == null) throw const UnauthorizedException();
    final secret = await AuthSecret.resolve(
      username: username,
      password: password,
      use: AuthSecretUse.reconfirm,
    );
    return _status(
      await instance.authenticatedPost(
        _apiUri('/photos/private/unlock'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'password': secret.authKey}),
      ),
    );
  }

  /// Closes the private collection on this session now.
  ///
  /// api: POST /api/v1/photos/private/lock
  static Future<PrivateCollectionStatus> lock() async => _status(
    await instance.authenticatedPost(_apiUri('/photos/private/lock')),
  );

  /// Reads a private collection status answer, or throws its status.
  static PrivateCollectionStatus _status(http.Response response) {
    final status = response.statusCode;
    if (status < 200 || status >= 300) {
      throw ApiException(status, 'Private collection request failed');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw Exception('Unexpected private collection response format');
    }
    return PrivateCollectionStatus.fromJson(decoded);
  }
}
