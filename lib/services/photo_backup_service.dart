import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The backup record API, `/api/v0/photos/backup-devices` (#3569): which
/// devices the account copies photos from, what each has on the Quark, and
/// what each says its own photo library holds.
class PhotoBackupService with AuthenticatedService {
  PhotoBackupService._();

  /// The shared service.
  static final PhotoBackupService instance = PhotoBackupService._();

  static const _json = {'Content-Type': 'application/json'};

  /// Where the device [id] lives, with [rest] after it.
  ///
  /// api: none
  static Uri _device(String id, [String rest = '']) => apiBaseUri.resolve(
    '/api/v0/photos/backup-devices/${Uri.encodeComponent(id)}$rest',
  );

  /// The account's devices, oldest first.
  ///
  /// api: GET /api/v0/photos/backup-devices
  static Future<List<PhotoBackupDevice>> list() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('/api/v0/photos/backup-devices'),
    );
    _check(response, 'list backup devices');
    final body = jsonDecode(response.body);
    final devices = body is Map<String, dynamic> ? body['devices'] : null;
    if (devices is! List) throw const FormatException('Invalid backup devices');
    return [
      for (final device in devices)
        if (device is Map<String, dynamic>) PhotoBackupDevice.fromJson(device),
    ];
  }

  /// Tells the Quark what the device [id] on [platform] read from its own
  /// photo library. A null [library] says it cannot read it, which clears
  /// what it said before.
  ///
  /// api: PUT /api/v0/photos/backup-devices/{id}
  static Future<void> reportLibrary(
    String id,
    String platform,
    DeviceLibrary? library,
  ) async {
    final response = await instance.authenticatedPut(
      _device(id),
      headers: _json,
      body: jsonEncode({
        'platform': platform,
        if (library != null)
          'library': {
            'count': library.count,
            'newestAt': ?library.newestAt?.toUtc().toIso8601String(),
          },
      }),
    );
    _check(response, 'report the photo library');
  }

  /// Tells the Quark the device [id] on [platform] just copied the photos
  /// that landed at [relPaths], at most 1000, on the storage device with
  /// [serial]. Returns how many the Quark found and recorded.
  ///
  /// api: POST /api/v0/photos/backup-devices/{id}/uploads
  static Future<int> recordUploads(
    String id,
    String platform,
    List<String> relPaths, {
    String? serial,
  }) async {
    final response = await instance.authenticatedPost(
      _device(id, '/uploads'),
      headers: _json,
      body: jsonEncode({
        'platform': platform,
        'serial': serial ?? '',
        'relPaths': relPaths,
      }),
    );
    _check(response, 'record copied photos');
    final body = jsonDecode(response.body);
    return body is Map<String, dynamic> ? body['recorded'] as int? ?? 0 : 0;
  }

  /// Drops the device [id] from the account's backup record. Its photos stay
  /// on the Quark.
  ///
  /// api: DELETE /api/v0/photos/backup-devices/{id}
  static Future<void> forget(String id) async {
    final response = await instance.authenticatedDelete(_device(id));
    _check(response, 'forget the backup device');
  }

  static void _check(http.Response response, String context) {
    final status = response.statusCode;
    if (status < 200 || status >= 300) throw ApiException(status, context);
  }
}
