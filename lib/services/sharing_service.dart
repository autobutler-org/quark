import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/path_grant.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The signed-in account may not see or change who has access to an item, in
/// the Quark's own words. It can still open the item, and send it.
class SharingRefusedException extends MessageException {
  /// Creates the refusal.
  const SharingRefusedException(super.message);
}

/// The sharing routes under `/api/v1/access` (#1911), open to any signed-in
/// account.
///
/// Every refusal the Quark sends from these routes is written for the person
/// sharing, such as "only the owner or an admin can change sharing" or "you
/// can't remove your own ownership; ask another owner or an admin", so
/// [throwApiError] passes it on.
class SharingService with AuthenticatedService {
  SharingService._();
  static final SharingService instance = SharingService._();

  /// Who has access to [relPath] on [deviceSerial], and whether the signed-in
  /// account may change it. A reader or writer is refused with a
  /// [SharingRefusedException].
  ///
  /// api: GET /api/v1/access
  static Future<PathAccess> load({
    required String deviceSerial,
    required String relPath,
  }) async {
    final response = await instance.authenticatedGet(
      _accessUri.replace(
        queryParameters: {'serial': deviceSerial, 'relPath': relPath},
      ),
    );
    try {
      return _access(response, 'load access');
    } on MessageException catch (e) {
      if (response.statusCode != 403) rethrow;
      throw SharingRefusedException(e.message);
    }
  }

  /// Gives the account [userId] or the group [groupId] [level] access to the
  /// path, `read`, `write` or `owner`, or changes the level it has. Answers
  /// with the path's access afterward.
  ///
  /// api: PUT /api/v1/access
  static Future<PathAccess> grant({
    required String deviceSerial,
    required String relPath,
    int? userId,
    int? groupId,
    required String level,
  }) async {
    final response = await instance.authenticatedPut(
      _accessUri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'deviceSerial': deviceSerial,
        'relPath': relPath,
        'userId': ?userId,
        'groupId': ?groupId,
        'level': level,
      }),
    );
    return _access(response, 'grant access');
  }

  /// Removes the access set on the path for the account [userId] or the group
  /// [groupId]. Answers with the path's access afterward.
  ///
  /// api: DELETE /api/v1/access
  static Future<PathAccess> revoke({
    required String deviceSerial,
    required String relPath,
    int? userId,
    int? groupId,
  }) async {
    final response = await instance.authenticatedDelete(
      _accessUri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'deviceSerial': deviceSerial,
        'relPath': relPath,
        'userId': ?userId,
        'groupId': ?groupId,
      }),
    );
    return _access(response, 'revoke access');
  }

  /// Every account and group a path can be shared with.
  ///
  /// api: GET /api/v1/access/principals
  static Future<SharePrincipals> principals() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/access/principals'),
    );
    throwUnlessOk(response, 'list principals');
    return SharePrincipals.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// The roots of what other accounts have shared with the signed-in one, for
  /// the file browser's Shared with me shortcut. An admin reaches every path
  /// without a grant, so the Quark answers them with an empty list.
  ///
  /// api: GET /api/v1/access/mine
  static Future<List<SharedRoot>> sharedWithMe() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/access/mine'),
    );
    throwUnlessOk(response, 'list what is shared with you');
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return [
      for (final item
          in (decoded['items'] as List? ?? const [])
              .whereType<Map<String, dynamic>>())
        SharedRoot.fromJson(item),
    ];
  }

  /// Where the folder at [relPath] is published as a website, or null when it
  /// is not. Only its owner or an admin may ask.
  ///
  /// api: GET /api/v1/sites
  static Future<Uri?> site({
    required String deviceSerial,
    required String relPath,
  }) async {
    final response = await instance.authenticatedGet(
      _sitesUri.replace(
        queryParameters: {'serial': deviceSerial, 'relPath': relPath},
      ),
    );
    return _siteUrl(response, 'load the published site');
  }

  /// Publishes the folder at [relPath] to anyone who can reach the Quark, or
  /// takes its site down. Answers with the site's address, null once down.
  ///
  /// api: PUT /api/v1/sites
  /// api: DELETE /api/v1/sites
  static Future<Uri?> setPublished({
    required String deviceSerial,
    required String relPath,
    required bool published,
  }) async {
    final send = published
        ? instance.authenticatedPut
        : instance.authenticatedDelete;
    final response = await send(
      _sitesUri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'deviceSerial': deviceSerial, 'relPath': relPath}),
    );
    return _siteUrl(response, 'change the published site');
  }

  /// api: none
  static Uri get _sitesUri => apiBaseUri.resolve('$apiBasePath/sites');

  static Uri? _siteUrl(http.Response response, String context) {
    throwUnlessOk(response, context);
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    final path = body['path'] as String? ?? '';
    return path.isEmpty ? null : apiBaseUri.resolve(path);
  }

  /// api: none
  static Uri get _accessUri => apiBaseUri.resolve('$apiBasePath/access');

  static PathAccess _access(http.Response response, String context) {
    throwUnlessOk(response, context);
    return PathAccess.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Throws for a refused [response], with the Quark's own words when it
  /// sent them.
}
