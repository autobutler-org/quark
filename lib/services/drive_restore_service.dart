import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/drive_restore.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_secret.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Restoring a Quark from a backup drive onto a replacement (#5393).
///
/// The `/setup/backup-drives` routes answer a Quark with no account, so they
/// carry no session. The Backup Key travels with both of them and is kept
/// nowhere by the app. The `/storage` routes are for the restored Quark and
/// are signed in like any other.
class DriveRestoreService with AuthenticatedService {
  DriveRestoreService._();

  /// The one instance, for the signed-in routes.
  static final DriveRestoreService instance = DriveRestoreService._();

  /// How long a check of a backup may take: the Quark reads the whole
  /// database dump off a USB drive before it answers.
  static const Duration inspectTimeout = Duration(minutes: 5);

  /// How long the restore's own request may take: the same check, then the
  /// database is written.
  static const Duration restoreTimeout = Duration(minutes: 15);

  /// Lists the backup drives plugged into a Quark with no account. A Quark
  /// that has one answers 409, which is a [DriveRestoreRefusedException].
  ///
  /// api: GET /api/v1/setup/backup-drives
  static Future<List<DriveRestoreDrive>> listDrives() async {
    final response = await sharedHttpClient
        .get(apiBaseUri.resolve('$apiBasePath/setup/backup-drives'))
        .timeout(kAuthRequestTimeout);
    final body = _read(response, 'look for a backup drive');
    return [
      for (final drive in body['drives'] as List? ?? const [])
        if (drive is Map<String, dynamic>) DriveRestoreDrive.fromJson(drive),
    ];
  }

  /// Checks the backup on [serial] against [backupKey] and answers what it
  /// would bring back. Nothing is written, on the drive or the Quark.
  /// [missingToBuiltIn] counts the files of a drive that is not plugged in
  /// toward the restore size and built-in free-space check. [run] picks a
  /// backup other than the newest.
  ///
  /// api: POST /api/v1/setup/backup-drives/inspect
  static Future<DriveRestoreSummary> inspect({
    required String serial,
    required String backupKey,
    required bool missingToBuiltIn,
    String? run,
  }) async => DriveRestoreSummary.fromJson(
    await _post(
      'inspect',
      'check the backup',
      inspectTimeout,
      serial: serial,
      backupKey: backupKey,
      missingToBuiltIn: missingToBuiltIn,
      run: run,
    ),
  );

  /// Restores the Quark from the backup on [serial]. When it returns the
  /// accounts are back and the files are being copied. [missingToBuiltIn]
  /// copies the files of a drive that is not plugged in onto built-in
  /// storage instead of leaving them on the backup drive.
  ///
  /// api: POST /api/v1/setup/backup-drives/restore
  static Future<DriveRestoreSummary> restore({
    required String serial,
    required String backupKey,
    required bool missingToBuiltIn,
    String? run,
  }) async {
    final body = await _post(
      'restore',
      'restore from the backup',
      restoreTimeout,
      serial: serial,
      backupKey: backupKey,
      run: run,
      missingToBuiltIn: missingToBuiltIn,
    );
    return DriveRestoreSummary.fromJson(
      body['summary'] as Map<String, dynamic>? ?? const {},
    );
  }

  /// Whether this Quark came back from a backup drive, and how the copy of
  /// its files is going.
  ///
  /// api: GET /api/v1/storage/drive-restore
  static Future<DriveRestoreStatus> status() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/storage/drive-restore'),
    );
    return DriveRestoreStatus.fromJson(_read(response, 'check the restore'));
  }

  /// Stops [status] from reporting a restore whose files are all back,
  /// returning the updated status (with `checklistDismissed` set when items
  /// still remain on the post-restore checklist).
  ///
  /// api: POST /api/v1/storage/drive-restore/dismiss
  static Future<DriveRestoreStatus> dismiss() async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/storage/drive-restore/dismiss'),
    );
    return DriveRestoreStatus.fromJson(_read(response, 'dismiss the restore'));
  }

  /// Reopens a dismissed finished restore's post-restore checklist while
  /// items remain undone (#6086).
  ///
  /// api: POST /api/v1/storage/drive-restore/reopen
  static Future<DriveRestoreStatus> reopen() async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/storage/drive-restore/reopen'),
    );
    return DriveRestoreStatus.fromJson(
      _read(response, 'reopen the restore checklist'),
    );
  }

  /// Marks one post-restore checklist [item] as [done] or undone (#6086).
  ///
  /// api: PUT /api/v1/storage/drive-restore/checklist
  static Future<DriveRestoreStatus> setChecklistItem({
    required String item,
    required bool done,
  }) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/storage/drive-restore/checklist'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'item': item, 'done': done}),
    );
    return DriveRestoreStatus.fromJson(
      _read(response, 'update the restore checklist'),
    );
  }

  /// Reads this Quark's Backup Key, re-confirmed with the admin's login
  /// [password]. The words are a secret: the caller shows them and keeps
  /// them nowhere.
  ///
  /// api: POST /api/v1/storage/backup-key
  static Future<List<String>> backupKey({required String password}) async {
    final username = AppSettings.instance.username;
    if (username == null) throw const UnauthorizedException();
    final secret = await AuthSecret.resolve(
      username: username,
      password: password,
      use: AuthSecretUse.reconfirm,
    );
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/storage/backup-key'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'password': secret.authKey}),
    );
    if (response.statusCode == 403) {
      throw const ApiException(403, 'show the Backup Key');
    }
    final body = _read(response, 'show the Backup Key');
    return [
      for (final word in body['words'] as List? ?? const [])
        if (word is String) word,
    ];
  }

  /// Records that an admin verified writing down this Quark's Backup Key
  /// (#6086). Never sends the words themselves.
  ///
  /// api: POST /api/v1/storage/backup-key/confirm
  static Future<void> confirmBackupKey() async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/storage/backup-key/confirm'),
    );
    _read(response, 'confirm the Backup Key');
  }

  /// api: none
  static Future<Map<String, dynamic>> _post(
    String route,
    String context,
    Duration timeout, {
    required String serial,
    required String backupKey,
    required bool missingToBuiltIn,
    String? run,
  }) async {
    final response = await sharedHttpClient
        .post(
          apiBaseUri.resolve('$apiBasePath/setup/backup-drives/$route'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'serial': serial,
            'backupKey': backupKey,
            'run': ?run,
            'missingToBuiltIn': missingToBuiltIn,
          }),
        )
        .timeout(timeout);
    return _read(response, context);
  }

  /// The JSON object of a 2xx [response]. A refusal carrying a `code` is a
  /// [DriveRestoreRefusedException]; any other failure is [throwApiError]'s.
  ///
  /// api: none
  static Map<String, dynamic> _read(http.Response response, String context) {
    Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      decoded = null;
    }
    final body = decoded is Map<String, dynamic> ? decoded : null;
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return body ?? const {};
    }
    final code = body?['code'];
    if (code is String && code.isNotEmpty) {
      final message = body?['error'];
      throw DriveRestoreRefusedException(
        code,
        serverMessage: message is String && message.trim().isNotEmpty
            ? message.trim()
            : null,
        requiredQuarkVersion: body?['requiredQuarkVersion'] as String?,
        neededBytes: (body?['neededBytes'] as num?)?.toInt(),
        freeBytes: (body?['freeBytes'] as num?)?.toInt(),
        earlierRuns: [
          for (final run in body?['earlierRuns'] as List? ?? const [])
            if (run is Map && run['run'] is String) run['run'] as String,
        ],
      );
    }
    throwApiError(response.statusCode, body?['error'], context);
  }
}
