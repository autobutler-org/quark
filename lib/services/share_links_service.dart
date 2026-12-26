import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/share_link.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';

/// Expiring public share link routes under `/api/v1/shares` (#1338).
///
/// Every refusal the Quark sends is written in plain language for the user, so
/// [throwUnlessOk] surfaces it through `Errors.message`.
class ShareLinksService with AuthenticatedService {
  ShareLinksService._();
  static final ShareLinksService instance = ShareLinksService._();

  /// Lists share links. When [relPath] is provided, returns links for that
  /// exact file or folder (owner or admin only). When omitted, returns all
  /// links created by the signed-in account, or all links on the Quark for an
  /// admin.
  ///
  /// api: GET /api/v1/shares
  static Future<List<ShareLink>> list({
    String? deviceSerial,
    String? relPath,
  }) async {
    final uri = relPath == null || relPath.isEmpty
        ? _sharesUri
        : _sharesUri.replace(
            queryParameters: {'serial': deviceSerial ?? '', 'relPath': relPath},
          );
    final response = await instance.authenticatedGet(uri);
    throwUnlessOk(response, 'load share links');
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return [
      for (final item
          in (decoded['items'] as List? ?? const [])
              .whereType<Map<String, dynamic>>())
        ShareLink.fromJson(item),
    ];
  }

  /// Creates an expiring public share link for [relPath] on [deviceSerial].
  ///
  /// [expiresInSeconds] sets the lifetime from now (`0` means never expires).
  /// When [password] is non-empty, recipients must enter it to open the link.
  ///
  /// api: POST /api/v1/shares
  static Future<ShareLink> create({
    required String deviceSerial,
    required String relPath,
    required int expiresInSeconds,
    String? password,
  }) async {
    final response = await instance.authenticatedPost(
      _sharesUri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'deviceSerial': deviceSerial,
        'relPath': relPath,
        'expiresInSeconds': expiresInSeconds,
        if (password != null && password.isNotEmpty) 'password': password,
      }),
    );
    return _decodeLink(response, 'create the share link');
  }

  /// Updates or extends the expiry of share link [id] to [expiresInSeconds]
  /// from now (`0` for never expires).
  ///
  /// api: PATCH /api/v1/shares/{id}
  static Future<ShareLink> updateExpiry({
    required int id,
    required int expiresInSeconds,
  }) async {
    final response = await instance.authenticatedPatch(
      _shareUri(id),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'expiresInSeconds': expiresInSeconds}),
    );
    return _decodeLink(response, 'extend the share link');
  }

  /// Revokes share link [id] immediately so it stops working at once.
  ///
  /// api: DELETE /api/v1/shares/{id}
  static Future<void> revoke(int id) async {
    final response = await instance.authenticatedDelete(_shareUri(id));
    throwUnlessOk(response, 'remove the share link');
  }

  /// Resolves a share link's relative [path] (such as `/s/<token>`) against
  /// the active Quark address.
  ///
  /// api: none
  static Uri resolveUrl(String path) => apiBaseUri.resolve(path);

  /// api: none
  static Uri get _sharesUri => apiBaseUri.resolve('$apiBasePath/shares');

  /// api: none
  static Uri _shareUri(int id) => apiBaseUri.resolve('$apiBasePath/shares/$id');

  static ShareLink _decodeLink(http.Response response, String context) {
    throwUnlessOk(response, context);
    return ShareLink.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }
}
