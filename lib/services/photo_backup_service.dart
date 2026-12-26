import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/backup_status.dart';
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The backup record API, `/api/v1/photos/backup-devices` (#3569, #3701):
/// which devices the account copies photos from, what each has on the Quark,
/// and what each says its own photo library holds.
class PhotoBackupService with AuthenticatedService {
  PhotoBackupService._();

  /// The shared service.
  static final PhotoBackupService instance = PhotoBackupService._();

  static const _json = {'Content-Type': 'application/json'};

  /// Where the device [id] lives, with [rest] after it.
  ///
  /// api: none
  static Uri _device(String id, [String rest = '']) => apiBaseUri.resolve(
    '$apiBasePath/photos/backup-devices/${Uri.encodeComponent(id)}$rest',
  );

  /// The account's devices (oldest first) alongside the account-level library
  /// index and offline-drive summary (#3701).
  ///
  /// api: GET /api/v1/photos/backup-devices
  static Future<BackupDevicesStatusResponse> listStatus() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/photos/backup-devices'),
    );
    _check(response, 'list backup devices');
    final body = jsonDecode(response.body);
    final devices = body is Map<String, dynamic> ? body['devices'] : null;
    if (devices is! List) throw const FormatException('Invalid backup devices');
    final libraryRaw = body is Map<String, dynamic> ? body['library'] : null;
    return BackupDevicesStatusResponse(
      devices: [
        for (final device in devices)
          if (device is Map<String, dynamic>)
            PhotoBackupDevice.fromJson(device),
      ],
      library: libraryRaw is Map<String, dynamic>
          ? BackupLibrarySummary.fromJson(libraryRaw)
          : const BackupLibrarySummary(),
    );
  }

  /// The account's devices, oldest first.
  ///
  /// api: none
  static Future<List<PhotoBackupDevice>> list() async =>
      (await listStatus()).devices;

  /// Tells the Quark what the device [id] on [platform] read from its own
  /// photo library, plus optional per-phone settings and reconciled counts
  /// (#3569, #3701). A null [library] says it cannot read it, which clears
  /// what it said before.
  ///
  /// api: PUT /api/v1/photos/backup-devices/{id}
  static Future<void> reportLibrary(
    String id,
    String platform,
    DeviceLibrary? library, {
    String? label,
    bool? backupEnabled,
    String? targetSerial,
    DateTime? lastFinishedAt,
  }) async {
    final response = await instance.authenticatedPut(
      _device(id),
      headers: _json,
      body: jsonEncode({
        'platform': platform,
        'label': ?label,
        'backupEnabled': ?backupEnabled,
        'targetSerial': ?targetSerial,
        'lastFinishedAt': ?lastFinishedAt?.toUtc().toIso8601String(),
        if (library != null)
          'library': {
            'access': ?library.access?.wireValue,
            'count': library.count,
            'safeCount': ?library.safeCount,
            'pendingCount': ?library.pendingCount,
            'failedCount': ?library.failedCount,
            'waitingICloudCount': ?library.waitingICloudCount,
            'removedOnQuarkCount': ?library.removedOnQuarkCount,
            'newestAt': ?library.newestAt?.toUtc().toIso8601String(),
            'newestSafeAt': ?library.newestSafeAt?.toUtc().toIso8601String(),
          },
      }),
    );
    _check(response, 'report the photo library');
  }

  /// Tells the Quark the device [id] on [platform] just copied the photos
  /// that landed at [relPaths], at most 1000, on the storage device with
  /// [serial]. Returns how many the Quark found and recorded.
  ///
  /// api: POST /api/v1/photos/backup-devices/{id}/uploads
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
  /// api: DELETE /api/v1/photos/backup-devices/{id}
  static Future<void> forget(String id) async {
    final response = await instance.authenticatedDelete(_device(id));
    _check(response, 'forget the backup device');
  }

  static void _check(http.Response response, String context) {
    final status = response.statusCode;
    if (status < 200 || status >= 300) throw ApiException(status, context);
  }
}
