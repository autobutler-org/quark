import 'package:flutter/foundation.dart';
import 'package:quark/models/backup_status.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/services/backup_device_identity.dart';
import 'package:quark/services/device_photo_library.dart';
import 'package:quark/services/photo_backup_service.dart';
import 'package:quark/services/photo_hashes_service.dart';
import 'package:quark/utils/backup_status_verdict.dart';
import 'package:quark/utils/photo_backup_status.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Live snapshot of this phone's backup state supplied to
/// [BackupStatusController] when running on iOS or Android (#3701).
class LocalPhoneBackupSnapshot {
  /// Creates a local phone snapshot.
  const LocalPhoneBackupSnapshot({
    required this.label,
    required this.backupEnabled,
    required this.access,
    required this.libraryCount,
    required this.safeCount,
    required this.pendingCount,
    this.targetSerial = '',
    this.targetDriveName,
    this.targetDriveOnline = true,
    this.isUploading = false,
    this.failedCount = 0,
    this.waitingICloudCount = 0,
    this.removedOnQuarkCount = 0,
    this.newestAt,
    this.newestSafeAt,
    this.lastFinishedAt,
    this.isQuarkUnverified = false,
  });

  /// User-chosen phone name or model label.
  final String label;

  /// Whether automatic phone backup is enabled on this phone.
  final bool backupEnabled;

  /// Current OS photo-library access permission.
  final BackupLibraryAccess access;

  /// Total photos and videos visible to Quark on this phone.
  final int libraryCount;

  /// Items on this phone confirmed safe on the Quark by content hash.
  final int safeCount;

  /// Items on this phone not yet safe on the Quark.
  final int pendingCount;

  /// Chosen storage serial, empty for built-in storage.
  final String targetSerial;

  /// Friendly name of the target storage device, when known.
  final String? targetDriveName;

  /// Whether the target storage device is currently plugged in.
  final bool targetDriveOnline;

  /// Whether a backup run is actively uploading now.
  final bool isUploading;

  /// Count of failed items that can be retried.
  final int failedCount;

  /// Count of iCloud-only items awaiting download on the phone.
  final int waitingICloudCount;

  /// Count of previously backed-up items deleted on the Quark.
  final int removedOnQuarkCount;

  /// Capture date of the newest item on the phone, if known.
  final DateTime? newestAt;

  /// Capture date of the newest safe item on the Quark, if known.
  final DateTime? newestSafeAt;

  /// When a full backup run last finished on this phone.
  final DateTime? lastFinishedAt;

  /// Whether the Quark could not be reached to confirm the phone's ledger.
  final bool isQuarkUnverified;
}

/// Coordinates per-phone and cross-device photo backup status in plain words
/// (#3701): verifies content hashes, publishes this phone's reconciled
/// snapshot to `PUT /api/v0/photos/backup-devices/{id}`, lists all account
/// devices from `GET /api/v0/photos/backup-devices`, and removes replaced
/// devices.
///
/// Every service and platform dependency is an injectable function parameter
/// with defaults pointing at the real static service methods, so unit tests
/// pass fakes without a mocking library.
class BackupStatusController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  BackupStatusController({
    Future<BackupDevicesStatusResponse> Function() listStatus =
        PhotoBackupService.listStatus,
    Future<void> Function(
          String id,
          String platform,
          DeviceLibrary? library, {
          String? label,
          bool? backupEnabled,
          String? targetSerial,
          DateTime? lastFinishedAt,
        })
        reportLibrary =
        PhotoBackupService.reportLibrary,
    Future<void> Function(String id) forgetDevice = PhotoBackupService.forget,
    Future<BackupHashesResult> Function(Iterable<String> hashes) checkHashes =
        PhotoHashesService.knownHashesStatusBatched,
    Future<LocalPhoneBackupSnapshot?> Function()? readLocalPhone,
    Future<DeviceLibrary?> Function({bool prompt}) readLibrary =
        readDevicePhotoLibrary,
    Future<String> Function() deviceId = BackupDeviceIdentity.id,
    String Function() platform = _defaultPlatform,
    DateTime Function() now = DateTime.now,
  }) : _listStatus = listStatus,
       _reportLibrary = reportLibrary,
       _forgetDevice = forgetDevice,
       _checkHashes = checkHashes,
       _readLocalPhone = readLocalPhone,
       _readLibrary = readLibrary,
       _deviceId = deviceId,
       _platformOf = platform,
       _now = now;

  final Future<BackupDevicesStatusResponse> Function() _listStatus;
  final Future<void> Function(
    String id,
    String platform,
    DeviceLibrary? library, {
    String? label,
    bool? backupEnabled,
    String? targetSerial,
    DateTime? lastFinishedAt,
  })
  _reportLibrary;
  final Future<void> Function(String id) _forgetDevice;
  final Future<BackupHashesResult> Function(Iterable<String> hashes)
  _checkHashes;
  final Future<LocalPhoneBackupSnapshot?> Function()? _readLocalPhone;
  final Future<DeviceLibrary?> Function({bool prompt}) _readLibrary;
  final Future<String> Function() _deviceId;
  final String Function() _platformOf;
  final DateTime Function() _now;

  static String _defaultPlatform() => BackupDeviceIdentity.platform;

  List<BackupStatusDeviceItem> _devices = const [];
  BackupLibrarySummary _library = const BackupLibrarySummary();
  bool _isLoading = false;
  Object? _error;
  String _errorAction = '';
  String? _forgettingId;

  /// Plain-English per-device status items, this device first.
  List<BackupStatusDeviceItem> get devices => _devices;

  /// Account-level library index and offline-drive summary from the server.
  BackupLibrarySummary get library => _library;

  /// Plain-English notice when the Quark's background hash index pass is still
  /// running, or null once complete.
  String? get indexNotice => _library.indexComplete
      ? null
      : 'Your Quark is still checking its photo library. Counts update once '
            'that finishes.';

  /// Whether a load is currently in flight.
  bool get isLoading => _isLoading;

  /// Failure from the last load or removal, worded by `Errors.backupStatus`.
  Object? get error => _error;

  /// Bare verb phrase for `Errors.backupStatus`.
  String get errorAction => _errorAction;

  /// Device id currently being removed, or null.
  String? get forgettingId => _forgettingId;

  /// Checks which of [hashes] are safely stored on the Quark using the batched
  /// `known-hashes` endpoint.
  Future<BackupHashesResult> verifyHashes(Iterable<String> hashes) =>
      _checkHashes(hashes);

  /// Publishes this phone's reconciled snapshot (when available) and loads
  /// every device's status from the Quark.
  Future<void> load() async {
    _isLoading = true;
    notifyListeners();
    try {
      final id = await _deviceId();
      final platform = _platformOf();
      final local = _readLocalPhone == null
          ? null
          : await _quietly(_readLocalPhone);

      if (local != null) {
        await _quietly(
          () => _reportLibrary(
            id,
            platform,
            DeviceLibrary(
              access: local.access,
              count: local.libraryCount,
              safeCount: local.safeCount,
              pendingCount: local.pendingCount,
              failedCount: local.failedCount,
              waitingICloudCount: local.waitingICloudCount,
              removedOnQuarkCount: local.removedOnQuarkCount,
              newestAt: local.newestAt,
              newestSafeAt: local.newestSafeAt,
            ),
            label: local.label,
            backupEnabled: local.backupEnabled,
            targetSerial: local.targetSerial,
            lastFinishedAt: local.lastFinishedAt,
          ),
        );
      } else {
        final legacyLibrary = await _quietly(() => _readLibrary(prompt: true));
        if (legacyLibrary != null) {
          await _quietly(() => _reportLibrary(id, platform, legacyLibrary));
        }
      }

      final response = await _listStatus();
      _library = response.library;
      final now = _now();
      final items = <BackupStatusDeviceItem>[];

      if (local != null) {
        final name = local.label.isNotEmpty
            ? local.label
            : photoBackupDeviceName(platform);
        final verdict = photoBackupDeviceVerdict(
          name: name,
          isThisDevice: true,
          now: now,
          access: local.access,
          backupEnabled: local.backupEnabled,
          targetDriveOnline: local.targetDriveOnline,
          targetDriveName: local.targetDriveName,
          isUploading: local.isUploading,
          libraryCount: local.libraryCount,
          safeCount: local.safeCount,
          pendingCount: local.pendingCount,
          failedCount: local.failedCount,
          waitingICloudCount: local.waitingICloudCount,
          removedOnQuarkCount: local.removedOnQuarkCount,
          lastFinishedAt: local.lastFinishedAt?.toLocal(),
          libraryNewestAt: local.newestAt,
          newestSafeAt: local.newestSafeAt,
          isQuarkUnverified: local.isQuarkUnverified,
        );
        items.add(
          BackupStatusDeviceItem(
            id: id,
            name: name,
            headline: verdict.headline,
            tone: verdict.tone,
            isThisDevice: true,
            detail: verdict.detail,
            pendingLabel: verdict.pendingLabel,
            facts: verdict.facts,
            canBackUpNow: verdict.canBackUpNow,
            canRetryAll: verdict.canRetryAll,
            canChangeAccess: verdict.canChangeAccess,
          ),
        );
      }

      for (final mine in [true, false]) {
        for (final device in response.devices) {
          final isMine = device.id == id;
          if (isMine != mine) continue;
          if (isMine && local != null) continue;
          items.add(
            backupStatusItemFromDevice(device, isThisDevice: isMine, now: now),
          );
        }
      }

      _devices = items;
      _error = null;
    } catch (e) {
      _error = e;
      _errorAction = 'check your photo backup';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Removes [id] from the account's device list without touching its photos
  /// on the Quark.
  Future<void> forget(String id) async {
    if (_forgettingId != null) return;
    _forgettingId = id;
    notifyListeners();
    try {
      await _forgetDevice(id);
      _devices = [
        for (final device in _devices)
          if (device.id != id) device,
      ];
      _error = null;
    } catch (e) {
      _error = e;
      _errorAction = 'remove the device';
    } finally {
      _forgettingId = null;
      notifyListeners();
    }
  }

  Future<T?> _quietly<T>(Future<T?> Function() call) async {
    try {
      return await call();
    } catch (e) {
      debugPrint('[backup_status_controller.dart] $e');
      return null;
    }
  }
}

/// Maps a live [PhoneBackupAccess] value to [BackupLibraryAccess].
BackupLibraryAccess backupLibraryAccessFromPhone(PhoneBackupAccess? access) =>
    switch (access) {
      PhoneBackupAccess.full => BackupLibraryAccess.full,
      PhoneBackupAccess.limited => BackupLibraryAccess.limited,
      PhoneBackupAccess.denied => BackupLibraryAccess.denied,
      null => BackupLibraryAccess.full,
    };
