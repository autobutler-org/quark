import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:quark/models/file_version.dart';
import 'package:quark/models/version_retention.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The file version history API: `/api/v1/versions`. Every call addresses one
/// file by its files-relative path; versions exist on the internal drive
/// only, so there is no device serial.
///
/// A refusal throws [ApiException] rather than going through [throwApiError]:
/// the handlers answer with the Go error's text, which is not copy for a
/// user, so the status code is what [Errors] reads.
class FileVersionsService with AuthenticatedService {
  FileVersionsService._();
  static final FileVersionsService instance = FileVersionsService._();

  /// The saved versions of the file at [path], newest first.
  ///
  /// api: GET /api/v1/versions
  static Future<List<FileVersion>> list(String path) async {
    final response = await instance.authenticatedGet(_uri('', path));
    _check(response, 'list file versions');
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return (body['versions'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(FileVersion.fromJson)
        .toList(growable: false);
  }

  /// The bytes of version [id] of the file at [path]. The whole version is
  /// held in memory, so the caller bounds what it asks for by
  /// [FileVersion.size].
  ///
  /// api: GET /api/v1/versions/{id}/content
  static Future<Uint8List> content(String path, String id) async {
    final response = await instance.authenticatedGet(
      _uri('/$id/content', path),
    );
    _check(response, 'load a file version');
    return response.bodyBytes;
  }

  /// The URL version [id] of the file at [path] streams from. It carries the
  /// session token, since a video player cannot send an Authorization
  /// header, and the Quark answers its Range requests, so the player seeks
  /// without downloading the whole version.
  ///
  /// api: GET /api/v1/versions/{id}/content
  static Uri contentUrl(String path, String id) {
    final token = AppSettings.instance.bearerToken;
    return apiBaseUri.replace(
      path: '$apiBasePath/versions/$id/content',
      queryParameters: {
        'path': path,
        if (token != null && token.isNotEmpty) 'token': token,
      },
    );
  }

  /// Puts the file at [path] back to version [id]. The Quark saves what the
  /// file held as a "Before restore" version first, and returns that backup.
  ///
  /// api: POST /api/v1/versions/{id}/restore
  static Future<FileVersion> restore(String path, String id) async {
    final response = await instance.authenticatedPost(
      _uri('/$id/restore', path),
    );
    _check(response, 'restore a file version');
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return FileVersion.fromJson(
      body['backup'] as Map<String, dynamic>? ?? const {},
    );
  }

  /// Saves what the file at [path] holds now as a named version called
  /// [label]. When the newest version already holds the same content the
  /// Quark copies nothing and gives that version the name instead, so either
  /// way the returned version carries [label].
  ///
  /// api: POST /api/v1/versions
  static Future<FileVersion> createNamed(String path, String label) async {
    final response = await instance.authenticatedPost(
      _uri('', null),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'path': path, 'kind': 'named', 'label': label}),
    );
    _check(response, 'save a named file version');
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return FileVersion.fromJson(
      body['version'] as Map<String, dynamic>? ?? const {},
    );
  }

  /// Deletes the named version [id] of the file at [path]. The Quark refuses
  /// an automatic version; retention removes those.
  ///
  /// api: DELETE /api/v1/versions/{id}
  static Future<void> delete(String path, String id) async {
    final response = await instance.authenticatedDelete(_uri('/$id', path));
    _check(response, 'delete a file version');
  }

  /// How long the folder at [path] keeps automatic versions, and what its
  /// files' versions use. An empty [path] is the root.
  ///
  /// api: GET /api/v1/versions/retention
  static Future<VersionRetention> retention(String path) async {
    final response = await instance.authenticatedGet(_uri('/retention', path));
    _check(response, 'load version retention');
    return VersionRetention.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// What setting [policy] on the folder at [path] would remove. Nothing is
  /// removed.
  ///
  /// api: GET /api/v1/versions/retention/preview
  static Future<VersionUsage> previewRetention(
    String path,
    VersionPolicy policy,
  ) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: '$apiBasePath/versions/retention/preview',
        queryParameters: {
          'path': path,
          'maxVersions': '${policy.maxVersions}',
          'maxAgeDays': '${policy.maxAgeDays}',
        },
      ),
    );
    _check(response, 'preview version retention');
    return VersionUsage.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Sets [policy] on the folder at [path]. The Quark queues a job that
  /// removes what the folder no longer keeps; the request removes nothing.
  ///
  /// api: PUT /api/v1/versions/retention
  static Future<void> setRetention(String path, VersionPolicy policy) async {
    final response = await instance.authenticatedPut(
      _uri('/retention', null),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'path': path, ...policy.toJson()}),
    );
    _check(response, 'set version retention');
  }

  /// api: none
  static Uri _uri(String suffix, String? path) => apiBaseUri.replace(
    path: '$apiBasePath/versions$suffix',
    queryParameters: path == null ? null : {'path': path},
  );

  static void _check(http.Response response, String context) =>
      throwUnlessOk(response, context, serverText: false);
}
