import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/camera_card_offer.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_secret.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

// cspell:words reallocated celsius

/// Health the Quark reported for one drive on `GET /storage/devices/status`.
///
/// [verdict] is `healthy`, `watch`, `replace-soon`, or `unknown`. A missing
/// object is not this class: the caller treats that as Unknown. Detail fields
/// are null when the Quark omitted them. [speedClass] is `diskProbe.speedClass`,
/// copied here so the detail panel can show it beside the health readings.
/// [worseThanDefault] is the Quark's own comparison with the current default
/// storage drive.
class StorageDriveHealth {
  /// Creates a report with the raw [verdict] string.
  const StorageDriveHealth({
    required this.verdict,
    this.reason,
    this.smartStatus,
    this.reallocatedSectors,
    this.pendingSectors,
    this.powerOnHours,
    this.temperatureCelsius,
    this.media,
    this.linkSpeed,
    this.speedClass,
    this.worseThanDefault = false,
  });

  /// Parses `health`, plus [speedClass] from `diskProbe` when the caller has it.
  factory StorageDriveHealth.fromJson(
    Map<String, dynamic> json, {
    String? speedClass,
  }) {
    return StorageDriveHealth(
      verdict: json['verdict'] as String? ?? '',
      reason: json['reason'] as String?,
      smartStatus: json['smartStatus'] as String?,
      reallocatedSectors: _asInt(json['reallocatedSectors']),
      pendingSectors: _asInt(json['pendingSectors']),
      powerOnHours: _asInt(json['powerOnHours']),
      temperatureCelsius: _asInt(json['temperatureCelsius']),
      media: json['media'] as String?,
      linkSpeed: json['linkSpeed'] as String?,
      speedClass: speedClass,
      worseThanDefault: json['worseThanDefault'] as bool? ?? false,
    );
  }

  /// `healthy`, `watch`, `replace-soon`, `unknown`, or a word this app does not know.
  final String verdict;

  /// The Quark's one-sentence reason.
  final String? reason;

  /// Overall SMART status, such as `passed` or `failed`.
  final String? smartStatus;

  /// Reallocated sector count, when the Quark sent one.
  final int? reallocatedSectors;

  /// Pending sector count, when the Quark sent one.
  final int? pendingSectors;

  /// Power-on hours, when the Quark sent them.
  final int? powerOnHours;

  /// Temperature in Celsius, when the Quark sent it.
  final int? temperatureCelsius;

  /// `spinning` or `solid-state`, when the Quark sent it.
  final String? media;

  /// Link speed, in the Quark's words.
  final String? linkSpeed;

  /// `diskProbe.speedClass`: `fast`, `medium`, `slow`, or `unknown`.
  final String? speedClass;

  /// True when the Quark says this drive is worse than the current default storage.
  final bool worseThanDefault;
}

int? _asInt(Object? value) => value is num ? value.toInt() : null;

/// `health` on a device status, with `diskProbe.speedClass` attached.
///
/// Null only when the Quark sent neither. An empty verdict still comes back,
/// and the page shows that as Unknown.
StorageDriveHealth? _driveHealth(Map<String, dynamic> json) {
  final probe = json['diskProbe'];
  final speed = probe is Map ? probe['speedClass'] as String? : null;
  final raw = json['health'];
  if (raw is! Map) {
    if (speed == null || speed.isEmpty) return null;
    return StorageDriveHealth(verdict: '', speedClass: speed);
  }
  return StorageDriveHealth.fromJson(
    Map<String, dynamic>.from(raw),
    speedClass: speed,
  );
}

class StorageDevice {
  const StorageDevice({
    required this.name,
    required this.devicePath,
    required this.mountPoint,
    required this.fileSystem,
    required this.totalBytes,
    required this.usedBytes,
    required this.availableBytes,
    required this.isInternal,
    required this.isEnabled,
    this.model = '',
    this.serial = '',
    this.role = 'unassigned',
    this.categories = const {},
    this.health,
    this.activeBackupJobId,
    this.needsRestart = false,
    this.cameraCard = false,
  });

  factory StorageDevice.fromJson(Map<String, dynamic> json) {
    // serial lives inside the nested usbInfo object
    final usbInfo = json['usbInfo'] as Map<String, dynamic>?;
    final serial = usbInfo?['serial'] as String? ?? '';

    final rawCats = json['categories'] as Map<String, dynamic>?;
    final categories = rawCats != null
        ? rawCats.map((k, v) => MapEntry(k, (v as num).toInt()))
        : const <String, int>{};

    return StorageDevice(
      name: json['name'] as String? ?? '',
      devicePath: json['devicePath'] as String? ?? '',
      mountPoint: json['mountPoint'] as String? ?? '',
      fileSystem: json['fileSystem'] as String? ?? '',
      totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
      usedBytes: (json['usedBytes'] as num?)?.toInt() ?? 0,
      availableBytes: (json['availableBytes'] as num?)?.toInt() ?? 0,
      isInternal: json['isInternal'] as bool? ?? false,
      isEnabled: json['isEnabled'] as bool? ?? false,
      model: json['model'] as String? ?? '',
      serial: serial,
      role: json['role'] as String? ?? 'unassigned',
      categories: categories,
      health: _driveHealth(json),
      activeBackupJobId: json['activeBackupJobId'] as String?,
      needsRestart: json['needsRestart'] as bool? ?? false,
      cameraCard: json['cameraCard'] as bool? ?? false,
    );
  }

  final String name;
  final String devicePath;
  final String mountPoint;
  final String fileSystem;
  final int totalBytes;
  final int usedBytes;
  final int availableBytes;
  final bool isInternal;
  final bool isEnabled;
  final String model;

  /// USB serial number; empty string for internal devices.
  final String serial;

  /// Device role: 'default-storage', 'snapshot-backup', or 'unassigned'.
  final String role;

  /// File category breakdown in bytes, e.g. {'documents': 1024, 'media': 2048}.
  final Map<String, int> categories;

  /// Health the Quark reported. Null when the status omitted it.
  final StorageDriveHealth? health;

  /// The snapshot backup pending or running onto this drive, whoever started
  /// it. Only a backup drive has one; null when nothing is running onto it.
  final String? activeBackupJobId;

  /// Whether the Quark sees this drive but cannot mount it until it restarts:
  /// it has no device node, as for a drive plugged into a container after the
  /// container started (#4018). Such a drive offers no Mount.
  final bool needsRestart;

  /// Whether this is a camera card: a mounted USB drive with a DCIM folder,
  /// whose photos the storage page offers to import (#4186).
  final bool cameraCard;

  /// Whether this device is detected but not yet mounted.
  bool get isUnmounted => !isInternal && mountPoint.isEmpty;

  double get usedPercent => totalBytes > 0 ? usedBytes / totalBytes * 100 : 0;

  String get usedDisplay =>
      '${formatBytes(usedBytes)} / ${formatBytes(totalBytes)}';

  /// Formats [bytes] with the same 1024-based units Health and the Files
  /// footer use (B, KB, MB, GB, TB). An exact byte count has no decimal;
  /// every larger unit shows one. Decimal GB made the same disk look larger
  /// on Devices (#2011).
  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var value = bytes.toDouble();
    var i = 0;
    while (value >= 1024 && i < units.length - 1) {
      value /= 1024;
      i++;
    }
    final digits = i == 0 ? 0 : 1;
    return '${value.toStringAsFixed(digits)} ${units[i]}';
  }
}

/// Calls `/api/v1/storage`: the drives the Quark manages, mounting, renaming and assigning roles, snapshot
/// backups, and restoring vaults from a snapshot-backup drive. Device listings are cached briefly.
class StorageService with AuthenticatedService {
  static final StorageService _instance = StorageService._();
  StorageService._();
  static StorageService get instance => _instance;

  // A 10-second TTL prevents hammering the expensive /storage/devices/status
  // endpoint. Simultaneous callers share a single in-flight Future so only one
  // HTTP request is ever in flight at a time (#1022).
  static const _deviceCacheTtl = Duration(seconds: 10);
  static List<StorageDevice>? _cachedDevices;
  static String? _hardwareUnavailableReason;
  static DateTime? _cachedAt;
  static Future<List<StorageDevice>>? _inFlight;

  /// Why the Quark manages no drives, as the code the last
  /// `GET /api/v1/storage/devices/status` sent: [multiInstance] (#2969) or
  /// [sharedHost] (#5458). Null when it mounts, ejects and assigns them.
  static String? get hardwareUnavailableReason => _hardwareUnavailableReason;

  /// The Quark runs as several instances on shared storage.
  static const String multiInstance = 'multi_instance';

  /// The Quark is one service among others on a computer it does not manage.
  static const String sharedHost = 'shared_host';

  /// Invalidate the device cache immediately (e.g. after mount/rename).
  static void invalidateDeviceCache() {
    _cachedDevices = null;
    _hardwareUnavailableReason = null;
    _cachedAt = null;
    _inFlight = null;
  }

  /// Returns all storage devices with their current status and display names.
  ///
  /// Results are cached for [_deviceCacheTtl]. Simultaneous callers share a
  /// single in-flight request so only one HTTP call is ever outstanding (#1022).
  static Future<List<StorageDevice>> listDevices() async {
    final now = DateTime.now();
    if (_cachedDevices != null &&
        _cachedAt != null &&
        now.difference(_cachedAt!) < _deviceCacheTtl) {
      return _cachedDevices!;
    }
    // Coalesce concurrent callers onto the same Future.
    _inFlight ??= _fetchDevices().then(
      (result) {
        _cachedDevices = result;
        _cachedAt = DateTime.now();
        _inFlight = null;
        return result;
      },
      onError: (Object e) {
        _inFlight = null;
        throw e;
      },
    );
    return _inFlight!;
  }

  /// api: GET /api/v1/storage/devices/status
  static Future<List<StorageDevice>> _fetchDevices() async {
    final uri = apiBaseUri.resolve('$apiBasePath/storage/devices/status');
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to list storage devices');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    // A Quark from before `hardware` only says `multiInstance`.
    final hardware = body['hardware'];
    _hardwareUnavailableReason = hardware is! Map<String, dynamic>
        ? (body['multiInstance'] == true ? multiInstance : null)
        : hardware['available'] == false
        ? hardware['reason'] as String? ?? ''
        : null;
    final devices = body['devices'];
    if (devices == null || devices is! List) return [];
    return devices
        .whereType<Map<String, dynamic>>()
        .map(StorageDevice.fromJson)
        .toList();
  }

  /// Mounts a USB device by serial. Requires the quark to be running as root.
  ///
  /// api: POST /api/v1/storage/devices/usb/{serial}
  static Future<void> mountDevice(String serial) async {
    final uri = apiBaseUri.resolve('$apiBasePath/storage/devices/usb/$serial');
    final response = await instance.authenticatedPost(uri);
    throwUnlessOk(response, 'Mount failed');
    // Device state changed — invalidate the cache so the next listDevices()
    // returns fresh data.
    invalidateDeviceCache();
  }

  /// Unmounts a USB storage device so it can be removed safely. The Storage
  /// tab's Eject action calls it (#1664).
  ///
  /// api: DELETE /api/v1/storage/devices/usb/{serial}
  static Future<void> unmountDevice(String serial) async {
    final uri = apiBaseUri.resolve('$apiBasePath/storage/devices/usb/$serial');
    final response = await instance.authenticatedDelete(uri);
    throwUnlessOk(response, 'Unmount failed');
    invalidateDeviceCache();
  }

  /// What the camera card [deviceSerial] offers to import: what its DCIM
  /// folder holds, whether it was imported already, and where the last
  /// import went (#4186). Admin-only on the Quark.
  ///
  /// api: GET /api/v1/storage/devices/camera-card
  static Future<CameraCardOffer> getCameraCard(String deviceSerial) async {
    final uri = apiBaseUri.replace(
      path: '$apiBasePath/storage/devices/camera-card',
      queryParameters: {'deviceSerial': deviceSerial},
    );
    final response = await instance.authenticatedGet(uri);
    throwUnlessOk(response, 'read the camera card', clientErrorsOnly: true);
    return CameraCardOffer.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Starts importing the camera card [deviceSerial] into
  /// [destinationPath] on [destinationSerial] ("" is built-in storage) and
  /// returns the camera-import job's id. With [eject] the Quark ejects the
  /// card once the import completes.
  ///
  /// api: POST /api/v1/storage/devices/camera-card/import
  static Future<int> startCameraImport({
    required String deviceSerial,
    required String destinationSerial,
    required String destinationPath,
    required bool eject,
  }) async {
    final uri = apiBaseUri.resolve(
      '$apiBasePath/storage/devices/camera-card/import',
    );
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'deviceSerial': deviceSerial,
        'destinationSerial': destinationSerial,
        'destinationPath': destinationPath,
        'eject': eject,
      }),
    );
    throwUnlessOk(response, 'start the import', clientErrorsOnly: true);
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return (data['jobId'] as num).toInt();
  }

  /// api: PUT /api/v1/storage/devices/role
  static Future<void> setDeviceRole({
    required String serial,
    required String role,
    required String username,
    required String password,
    bool acknowledgeHealth = false,
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/storage/devices/role');
    final secret = await AuthSecret.resolve(
      username: username,
      password: password,
      use: AuthSecretUse.reconfirm,
    );
    final response = await instance.authenticatedPut(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'serial': serial,
        'role': role,
        'username': username,
        'password': secret.authKey,
        if (acknowledgeHealth) 'acknowledgeHealth': true,
      }),
    );
    throwUnlessOk(response, 'Failed to set role');
    invalidateDeviceCache();
  }

  /// Starts a snapshot backup onto [targetDeviceSerial] and returns its job
  /// id. [sourceSerials] names the data drives to copy, built-in storage as
  /// ""; null copies every data drive (#3984). It sends no password: the chat
  /// and vault are backed up as ciphertext (#3460).
  ///
  /// api: POST /api/v1/storage/devices/snapshot-backup
  static Future<String> startSnapshotBackup({
    required String targetDeviceSerial,
    List<String>? sourceSerials,
    bool acknowledgeHealth = false,
  }) async {
    final uri = apiBaseUri.resolve(
      '$apiBasePath/storage/devices/snapshot-backup',
    );
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'targetDeviceSerial': targetDeviceSerial,
        'sourceSerials': ?sourceSerials,
        if (acknowledgeHealth) 'acknowledgeHealth': true,
      }),
    );
    throwUnlessOk(response, 'Failed to start backup');
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return data['jobId'] as String;
  }

  /// api: GET /api/v1/storage/devices/snapshot-backup/status/{jobId}
  static Future<BackupJobStatus> getSnapshotBackupStatus(String jobId) async {
    final uri = apiBaseUri.resolve(
      '$apiBasePath/storage/devices/snapshot-backup/status/$jobId',
    );
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to get backup status');
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return BackupJobStatus.fromJson(data);
  }

  /// Checks the backup [run] on [deviceSerial] against its manifest, or the
  /// newest complete run when [run] is null. The answer names the run.
  ///
  /// api: POST /api/v1/storage/devices/snapshot-backup/verify
  static Future<VerifyResult> verifySnapshotBackup({
    required String deviceSerial,
    bool full = false,
    String? run,
  }) async {
    final uri = apiBaseUri.resolve(
      '$apiBasePath/storage/devices/snapshot-backup/verify',
    );
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'deviceSerial': deviceSerial,
        'full': full,
        'run': ?run,
      }),
    );
    // A drive with no complete run is a 400 here, in the Quark's words, and
    // a 404 is a drive that is not attached: neither is [Errors.noBackupsYet].
    throwUnlessOk(response, 'Verify failed', clientErrorsOnly: true);
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return VerifyResult.fromJson(data);
  }

  /// Restores every account's vault from the snapshot backup on
  /// [deviceSerial] (#3664). [password] is the admin's login password; the
  /// request sends its auth key, the same re-confirmation `DELETE /vault`
  /// takes. A 4xx whose body carries `error` is a [MessageException]; a 5xx
  /// stays an [ApiException].
  ///
  /// [run] is the backup to restore from; null is the newest complete one.
  ///
  /// api: POST /api/v1/storage/devices/snapshot-backup/restore-vault
  static Future<VaultRestoreResult> restoreSnapshotVault({
    required String deviceSerial,
    required String password,
    String? run,
  }) async => VaultRestoreResult.fromJson(
    await _restoreFromBackup(
      'restore-vault',
      'restore the vaults',
      deviceSerial: deviceSerial,
      password: password,
      run: run,
    ),
  );

  /// Restores the chat from the snapshot backup on [deviceSerial] (#2428),
  /// re-confirmed with the admin's login [password] as
  /// [restoreSnapshotVault] is. The Quark restores only into an empty chat
  /// and matches accounts by username. A 4xx whose body carries `error` is a
  /// [MessageException]; a 5xx stays an [ApiException].
  ///
  /// [run] is the backup to restore from; null is the newest complete one.
  ///
  /// api: POST /api/v1/storage/devices/snapshot-backup/restore-chat
  static Future<ChatRestoreResult> restoreSnapshotChat({
    required String deviceSerial,
    required String password,
    String? run,
  }) async => ChatRestoreResult.fromJson(
    await _restoreFromBackup(
      'restore-chat',
      'restore the chat',
      deviceSerial: deviceSerial,
      password: password,
      run: run,
    ),
  );

  /// Restores every account's albums, favorites and settings from the
  /// snapshot backup on [deviceSerial] (#4214), re-confirmed with the admin's
  /// login [password] as [restoreSnapshotVault] is. The Quark restores only
  /// when no account has an album or a favorite yet, and matches accounts by
  /// username. A 4xx whose body carries `error` is a [MessageException]; a
  /// 5xx stays an [ApiException].
  ///
  /// [run] is the backup to restore from; null is the newest complete one.
  ///
  /// api: POST /api/v1/storage/devices/snapshot-backup/restore-library
  static Future<LibraryRestoreResult> restoreSnapshotLibrary({
    required String deviceSerial,
    required String password,
    String? run,
  }) async => LibraryRestoreResult.fromJson(
    await _restoreFromBackup(
      'restore-library',
      'restore albums and favorites',
      deviceSerial: deviceSerial,
      password: password,
      run: run,
    ),
  );

  /// Posts a vault, chat or library restore to `snapshot-backup/<route>` with the auth
  /// key of [password], and answers the Quark's JSON. [context] names the
  /// action for the errors [_throwUnlessRunOk] raises.
  ///
  /// api: none
  static Future<Map<String, dynamic>> _restoreFromBackup(
    String route,
    String context, {
    required String deviceSerial,
    required String password,
    String? run,
  }) async {
    final username = AppSettings.instance.username;
    if (username == null) throw const UnauthorizedException();
    final secret = await AuthSecret.resolve(
      username: username,
      password: password,
      use: AuthSecretUse.reconfirm,
    );
    final uri = apiBaseUri.resolve(
      '$apiBasePath/storage/devices/snapshot-backup/$route',
    );
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'deviceSerial': deviceSerial,
        'password': secret.authKey,
        'run': ?run,
      }),
    );
    _throwUnlessRunOk(response, context, run);
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// Starts copying the files a snapshot holds on [deviceSerial] back onto
  /// the drives they came from (#4009). With [missingToBuiltIn], the files of
  /// a drive that is no longer attached go to built-in storage. The copy runs
  /// as a job; a 4xx whose body carries `error` is a [MessageException].
  /// [run] is the backup to restore; null is the newest complete one.
  ///
  /// api: POST /api/v1/storage/devices/snapshot-backup/restore-files
  static Future<FilesRestoreResult> restoreSnapshotFiles({
    required String deviceSerial,
    required bool missingToBuiltIn,
    String? run,
  }) async {
    final uri = apiBaseUri.resolve(
      '$apiBasePath/storage/devices/snapshot-backup/restore-files',
    );
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'deviceSerial': deviceSerial,
        'missingToBuiltIn': missingToBuiltIn,
        'run': ?run,
      }),
    );
    _throwUnlessRunOk(response, 'restore the files', run);
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return FilesRestoreResult.fromJson(data);
  }

  /// The complete backups on the backup drive [deviceSerial], newest first.
  /// Admin-only on the Quark.
  ///
  /// api: GET /api/v1/storage/devices/snapshot-backup/runs
  static Future<List<BackupRun>> listBackupRuns(String deviceSerial) async {
    final uri = apiBaseUri.replace(
      path: '$apiBasePath/storage/devices/snapshot-backup/runs',
      queryParameters: {'deviceSerial': deviceSerial},
    );
    final response = await instance.authenticatedGet(uri);
    throwUnlessOk(response, 'list the backups', clientErrorsOnly: true);
    final runs = (jsonDecode(response.body) as Map<String, dynamic>)['runs'];
    return [
      if (runs is List)
        for (final run in runs.whereType<Map<String, dynamic>>())
          BackupRun.fromJson(run),
    ];
  }

  /// Deletes the backup [run] from [deviceSerial] for good. A 409, a backup
  /// or restore using the drive, is an [ApiException] for
  /// [Errors.backupRun] to word.
  ///
  /// api: DELETE /api/v1/storage/devices/snapshot-backup/runs
  static Future<void> deleteBackupRun({
    required String deviceSerial,
    required String run,
  }) async {
    final uri = apiBaseUri.resolve(
      '$apiBasePath/storage/devices/snapshot-backup/runs',
    );
    final response = await instance.authenticatedDelete(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'deviceSerial': deviceSerial, 'run': run}),
    );
    if (response.statusCode == 409) {
      throw const ApiException(409, 'delete the backup');
    }
    throwUnlessOk(response, 'delete the backup', clientErrorsOnly: true);
  }

  /// The schedule of the backup drive [deviceSerial] (#3984). Admin-only on
  /// the Quark; a drive without the backup role is a 400.
  ///
  /// api: GET /api/v1/storage/devices/snapshot-backup/schedule
  static Future<BackupSchedule> getBackupSchedule(String deviceSerial) async {
    final uri = apiBaseUri.replace(
      path: '$apiBasePath/storage/devices/snapshot-backup/schedule',
      queryParameters: {'deviceSerial': deviceSerial},
    );
    final response = await instance.authenticatedGet(uri);
    throwUnlessOk(response, 'read the backup schedule', clientErrorsOnly: true);
    return BackupSchedule.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Saves how often the Quark backs up onto [deviceSerial] and which data
  /// drives it copies, built-in storage as ""; an empty [sourceSerials] is
  /// every data drive. When the backup is due and the drive is attached, the
  /// Quark starts it at once and the answer's [BackupSchedule.jobId] names it.
  ///
  /// api: PUT /api/v1/storage/devices/snapshot-backup/schedule
  static Future<BackupSchedule> setBackupSchedule({
    required String deviceSerial,
    required BackupCadence cadence,
    required List<String> sourceSerials,
  }) async {
    final uri = apiBaseUri.resolve(
      '$apiBasePath/storage/devices/snapshot-backup/schedule',
    );
    final response = await instance.authenticatedPut(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'deviceSerial': deviceSerial,
        'cadence': cadence.name,
        'sourceSerials': sourceSerials,
      }),
    );
    throwUnlessOk(response, 'save the backup schedule', clientErrorsOnly: true);
    return BackupSchedule.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// A refused restore. A 404 for the newest backup ([run] null) means the
  /// drive holds none yet, an [ApiException] for [Errors.backupRun]; anything
  /// else keeps the Quark's 4xx text.
  static void _throwUnlessRunOk(
    http.Response response,
    String context,
    String? run,
  ) {
    if (run == null && response.statusCode == 404) {
      throw ApiException(404, context);
    }
    throwUnlessOk(response, context, clientErrorsOnly: true);
  }
}

/// One complete backup on a backup drive, as
/// `GET /storage/devices/snapshot-backup/runs` lists it.
class BackupRun {
  /// Creates a run.
  const BackupRun({
    required this.folder,
    this.completedAt,
    this.sizeBytes = 0,
    this.drives = const [],
    this.futureDated = false,
  });

  /// Parses one entry of `runs`. A missing list is empty, a missing size 0.
  factory BackupRun.fromJson(Map<String, dynamic> json) {
    final drives = json['drives'];
    return BackupRun(
      folder: json['folder'] as String? ?? '',
      completedAt: DateTime.tryParse(json['completedAt'] as String? ?? ''),
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      drives: [
        if (drives is List)
          for (final d in drives.whereType<Map<String, dynamic>>())
            (
              folder: d['folder'] as String? ?? '',
              serial: d['serial'] as String? ?? '',
              name: d['name'] as String? ?? '',
            ),
      ],
      futureDated: json['futureDated'] == true,
    );
  }

  /// The run's folder under `backups/`, as "2026-11-02 09.00". It names the
  /// run in every request.
  final String folder;

  /// When the run completed. Null when the Quark did not say.
  final DateTime? completedAt;

  /// The bytes the run's files hold. Files unchanged between runs are shared,
  /// so deleting the run can free less than this.
  final int sizeBytes;

  /// Each data drive the run holds: its folder in the run, serial, and name.
  final List<({String folder, String serial, String name})> drives;

  /// Whether the run is stamped later than the Quark's clock. While a drive
  /// holds one, its old backups are not removed (#5183).
  final bool futureDated;
}

/// How often a backup drive backs up on its own (#3984). Each name is the
/// word the Quark sends.
enum BackupCadence {
  off,
  daily,
  weekly,
  monthly;

  /// The cadence named [raw]. A word the app does not know is [off], as it
  /// is on the Quark.
  static BackupCadence parse(Object? raw) =>
      values.firstWhere((c) => c.name == raw, orElse: () => off);
}

/// A backup drive's schedule, as `GET` and
/// `PUT /storage/devices/snapshot-backup/schedule` answer it.
class BackupSchedule {
  /// Creates a schedule. The defaults are a drive with none.
  const BackupSchedule({
    this.cadence = BackupCadence.off,
    this.sourceSerials = const [],
    this.waitingForDrive = false,
    this.jobId,
  });

  /// Parses the answer. A missing field is its default.
  factory BackupSchedule.fromJson(Map<String, dynamic> json) {
    final sources = json['sourceSerials'];
    return BackupSchedule(
      cadence: BackupCadence.parse(json['cadence']),
      sourceSerials: [if (sources is List) ...sources.whereType<String>()],
      waitingForDrive: json['waitingForDrive'] as bool? ?? false,
      jobId: json['jobId'] as String?,
    );
  }

  /// How often the Quark backs up onto the drive.
  final BackupCadence cadence;

  /// The data drives it copies, built-in storage as ""; empty is every one.
  final List<String> sourceSerials;

  /// Whether a backup is due and waits for the drive to be plugged in.
  final bool waitingForDrive;

  /// The backup a save started because it was due. Null when none started.
  final String? jobId;
}

class BackupJobStatus {
  final String id;
  final String status;
  final double progress;
  final int totalFiles;
  final int filesCopied;
  final int filesSkipped;
  final int totalBytes;
  final int bytesCopied;
  final String? errorMsg;

  /// What the app calls the drive backed up onto. Null when the Quark did
  /// not say.
  final String? targetName;

  /// What the app calls each drive copied, in copy order. Empty before the
  /// backup starts scanning.
  final List<String> sourceNames;

  /// The drive being copied now. Null before copying starts and after the
  /// backup completes.
  final String? currentSource;

  const BackupJobStatus({
    required this.id,
    required this.status,
    required this.progress,
    required this.totalFiles,
    required this.filesCopied,
    required this.filesSkipped,
    required this.totalBytes,
    required this.bytesCopied,
    this.errorMsg,
    this.targetName,
    this.sourceNames = const [],
    this.currentSource,
  });

  factory BackupJobStatus.fromJson(Map<String, dynamic> json) {
    return BackupJobStatus(
      id: json['id'] as String? ?? '',
      status: json['status'] as String? ?? '',
      progress: (json['progress'] as num?)?.toDouble() ?? 0,
      totalFiles: (json['totalFiles'] as num?)?.toInt() ?? 0,
      filesCopied: (json['filesCopied'] as num?)?.toInt() ?? 0,
      filesSkipped: (json['filesSkipped'] as num?)?.toInt() ?? 0,
      totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
      bytesCopied: (json['bytesCopied'] as num?)?.toInt() ?? 0,
      errorMsg: json['errorMsg'] as String?,
      targetName: _nonEmpty(json['targetName']),
      sourceNames: [
        if (json['sourceNames'] case final List<dynamic> names)
          ...names.whereType<String>(),
      ],
      currentSource: _nonEmpty(json['currentSource']),
    );
  }

  bool get isRunning =>
      status == 'PENDING' ||
      status == 'SCANNING' ||
      status == 'COPYING' ||
      status == 'PRUNING';
  bool get isComplete => status == 'COMPLETED';
  bool get isFailed => status == 'FAILED';
}

class VerifyResult {
  final int ok;
  final List<String> missing;
  final List<String> corrupted;
  final List<String> added;

  /// The run the Quark checked. Null when it did not say.
  final String? run;

  const VerifyResult({
    required this.ok,
    this.missing = const [],
    this.corrupted = const [],
    this.added = const [],
    this.run,
  });

  factory VerifyResult.fromJson(Map<String, dynamic> json) {
    return VerifyResult(
      run: _nonEmpty(json['run']),
      ok: (json['ok'] as num?)?.toInt() ?? 0,
      missing: (json['missing'] as List<dynamic>?)?.cast<String>() ?? [],
      corrupted: (json['corrupted'] as List<dynamic>?)?.cast<String>() ?? [],
      added: (json['added'] as List<dynamic>?)?.cast<String>() ?? [],
    );
  }

  bool get isHealthy => missing.isEmpty && corrupted.isEmpty;
}

/// What `POST /storage/devices/snapshot-backup/restore-vault` restored.
///
/// Counts and name lists default to empty when the Quark omits them.
/// [backupPasswordAccounts] is who must unlock with the password they had
/// when the backup was taken, which is every account after a move to new
/// hardware.
class VaultRestoreResult {
  /// Creates a result. Omitted lists are empty and omitted counts are zero.
  const VaultRestoreResult({
    this.accounts = 0,
    this.items = 0,
    this.unmatchedUsers = const [],
    this.backupPasswordAccounts = const [],
    this.restoredAccounts = const [],
    this.run,
  });

  /// Parses the restore answer. A missing field is zero or an empty list.
  factory VaultRestoreResult.fromJson(Map<String, dynamic> json) {
    return VaultRestoreResult(
      run: _nonEmpty(json['run']),
      accounts: (json['accounts'] as num?)?.toInt() ?? 0,
      items: (json['items'] as num?)?.toInt() ?? 0,
      unmatchedUsers: _names(json['unmatchedUsers']),
      backupPasswordAccounts: _names(json['backupPasswordAccounts']),
      restoredAccounts: _names(json['restoredAccounts']),
    );
  }

  /// How many accounts got a vault back.
  final int accounts;

  /// How many vault entries came back.
  final int items;

  /// Usernames in the backup with no account here. A restore that has any
  /// is refused, so a success leaves this empty.
  final List<String> unmatchedUsers;

  /// Restored accounts whose vault opens with the backup-time password.
  final List<String> backupPasswordAccounts;

  /// Every account that got a vault back.
  final List<String> restoredAccounts;

  /// The run the vaults came from. Null when the Quark did not say.
  final String? run;
}

/// What `POST /storage/devices/snapshot-backup/restore-chat` restored.
///
/// Counts and the name list default to empty when the Quark omits them.
class ChatRestoreResult {
  /// Creates a result. An omitted list is empty and omitted counts are zero.
  const ChatRestoreResult({
    this.channels = 0,
    this.messages = 0,
    this.unmatchedUsers = const [],
    this.run,
  });

  /// Parses the restore answer. A missing field is zero or an empty list.
  factory ChatRestoreResult.fromJson(Map<String, dynamic> json) {
    return ChatRestoreResult(
      run: _nonEmpty(json['run']),
      channels: (json['channels'] as num?)?.toInt() ?? 0,
      messages: (json['messages'] as num?)?.toInt() ?? 0,
      unmatchedUsers: _names(json['unmatchedUsers']),
    );
  }

  /// How many channels came back, general and direct messages included.
  final int channels;

  /// How many messages came back.
  final int messages;

  /// Usernames in the backup with no account here, sorted. Their messages
  /// show no author, and their memberships, reactions and chat keys were not
  /// restored.
  final List<String> unmatchedUsers;

  /// The run the chat came from. Null when the Quark did not say.
  final String? run;
}

/// What `POST /storage/devices/snapshot-backup/restore-library` restored.
///
/// Counts and the name list default to empty when the Quark omits them.
class LibraryRestoreResult {
  /// Creates a result. An omitted list is empty and omitted counts are zero.
  const LibraryRestoreResult({
    this.albums = 0,
    this.favorites = 0,
    this.unattachedDriveItems = 0,
    this.unmatchedUsers = const [],
    this.run,
  });

  /// Parses the restore answer. A missing field is zero or an empty list.
  factory LibraryRestoreResult.fromJson(Map<String, dynamic> json) {
    return LibraryRestoreResult(
      run: _nonEmpty(json['run']),
      albums: (json['albums'] as num?)?.toInt() ?? 0,
      favorites: (json['favorites'] as num?)?.toInt() ?? 0,
      unattachedDriveItems:
          (json['unattachedDriveItems'] as num?)?.toInt() ?? 0,
      unmatchedUsers: _names(json['unmatchedUsers']),
    );
  }

  /// How many albums people made came back. Favorites albums are not counted.
  final int albums;

  /// How many favorites came back.
  final int favorites;

  /// How many favorites and album photos are on a drive that is not plugged
  /// in. They were kept, and show again once the drive is back.
  final int unattachedDriveItems;

  /// Usernames in the backup with no account here, sorted. Their albums,
  /// favorites and settings were not restored.
  final List<String> unmatchedUsers;

  /// The run the library came from. Null when the Quark did not say.
  final String? run;
}

/// A file restore the Quark queued, as
/// `POST /storage/devices/snapshot-backup/restore-files` answers it.
class FilesRestoreResult {
  /// Creates a result.
  const FilesRestoreResult({
    required this.jobId,
    this.folders = const [],
    this.missing = const [],
    this.run,
  });

  /// Parses the answer. A missing list is empty.
  factory FilesRestoreResult.fromJson(Map<String, dynamic> json) {
    final folders = json['folders'];
    return FilesRestoreResult(
      jobId: json['jobId'] as String? ?? '',
      run: _nonEmpty(json['run']),
      folders: [
        if (folders is List)
          for (final f in folders.whereType<Map<String, dynamic>>())
            (
              folder: f['folder'] as String? ?? '',
              toBuiltIn: f['toBuiltIn'] as bool? ?? false,
            ),
      ],
      missing: _names(json['missing']),
    );
  }

  /// The job copying the files.
  final String jobId;

  /// Each drive's folder on the backup drive being restored, and whether it
  /// goes to built-in storage because its drive is gone.
  final List<({String folder, bool toBuiltIn})> folders;

  /// The folders left on the backup drive because their drive is gone.
  final List<String> missing;

  /// The run being restored. Null when the Quark did not say.
  final String? run;
}

List<String> _names(Object? value) {
  if (value is! List) return const [];
  return [
    for (final name in value)
      if (name is String) name,
  ];
}

String? _nonEmpty(Object? raw) => raw is String && raw.isNotEmpty ? raw : null;
