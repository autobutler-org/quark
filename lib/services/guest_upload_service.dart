import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/guest_upload_link.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/share_links_service.dart';

/// Album guest upload link routes under
/// `/api/v1/albums/{id}/guest-upload-links` (#4183).
///
/// Reuses [ShareLinksService.resolveUrl] so `/u/<token>` links resolve against
/// the active Quark address identically to `/s/<token>` share links.
class GuestUploadService with AuthenticatedService {
  GuestUploadService._();

  /// Singleton service instance.
  static final GuestUploadService instance = GuestUploadService._();

  /// Lists guest upload links and contributor summaries for [albumId].
  ///
  /// api: GET /api/v1/albums/{id}/guest-upload-links
  static Future<GuestUploadLinksResult> list(int albumId) async {
    final response = await instance.authenticatedGet(_linksUri(albumId));
    throwUnlessOk(response, 'load guest upload links');
    return GuestUploadLinksResult.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Creates a write-only guest upload link for [albumId].
  ///
  /// [expiresInSeconds] sets the lifetime from now (`0` means never expires).
  /// [relPath] sets the target album folder (empty uses the album default).
  /// [maxUploads] and [maxBytes] optionally override the per-link caps.
  ///
  /// api: POST /api/v1/albums/{id}/guest-upload-links
  static Future<GuestUploadLink> create(
    int albumId, {
    required int expiresInSeconds,
    String? deviceSerial,
    String? relPath,
    int? maxUploads,
    int? maxBytes,
  }) async {
    final response = await instance.authenticatedPost(
      _linksUri(albumId),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'expiresInSeconds': expiresInSeconds,
        if (deviceSerial != null && deviceSerial.isNotEmpty)
          'deviceSerial': deviceSerial,
        if (relPath != null && relPath.isNotEmpty) 'relPath': relPath,
        'maxUploads': ?maxUploads,
        'maxBytes': ?maxBytes,
      }),
    );
    return _decodeLink(response, 'create the upload link');
  }

  /// Extends or changes the expiry of guest upload link [linkId] on [albumId]
  /// to [expiresInSeconds] from now (`0` for never expires).
  ///
  /// api: PATCH /api/v1/albums/{id}/guest-upload-links/{linkId}
  static Future<GuestUploadLink> updateExpiry(
    int albumId, {
    required int linkId,
    required int expiresInSeconds,
  }) async {
    final response = await instance.authenticatedPatch(
      _linkUri(albumId, linkId),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'expiresInSeconds': expiresInSeconds}),
    );
    return _decodeLink(response, 'extend the upload link');
  }

  /// Revokes guest upload link [linkId] on [albumId] immediately. Photos
  /// already added stay in the album and folder.
  ///
  /// api: DELETE /api/v1/albums/{id}/guest-upload-links/{linkId}
  static Future<void> revoke(int albumId, {required int linkId}) async {
    final response = await instance.authenticatedDelete(
      _linkUri(albumId, linkId),
    );
    throwUnlessOk(response, 'remove the upload link');
  }

  /// Resolves a guest upload link's relative [path] (`/u/<token>`) against the
  /// active Quark address.
  ///
  /// api: none
  static Uri resolveUrl(String path) => ShareLinksService.resolveUrl(path);

  /// api: none
  static Uri _linksUri(int albumId) =>
      apiBaseUri.resolve('$apiBasePath/albums/$albumId/guest-upload-links');

  /// api: none
  static Uri _linkUri(int albumId, int linkId) => apiBaseUri.resolve(
    '$apiBasePath/albums/$albumId/guest-upload-links/$linkId',
  );

  static GuestUploadLink _decodeLink(http.Response response, String context) {
    throwUnlessOk(response, context);
    return GuestUploadLink.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }
}
