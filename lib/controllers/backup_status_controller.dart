import 'package:flutter/foundation.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/backup_status.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/services/backup_device_identity.dart';
import 'package:quark/services/device_photo_library.dart';
import 'package:quark/services/photo_backup_service.dart';
import 'package:quark/services/photo_hashes_service.dart';
import 'package:quark/utils/backup_status_verdict.dart';
import 'package:quark/utils/error_text.dart';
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

/// Coordinates per-phone, per-library, and not-yet photo backup status in
/// plain words (#3701): verifies content hashes in bounded batches with a
/// progress message, skips redundant full checks when `hashEpoch` has not
/// moved, recomputes counts incrementally after deletes and edits on the phone
/// or Quark, builds the per-library view across personal/shared libraries and
/// shared albums, and retries not-yet items.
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
    Future<BackupHashesResult> Function(
          Iterable<String> hashes, {
          void Function(int checked, int total)? onProgress,
        })
        checkHashes =
        _defaultCheckHashes,
    Future<void> Function(List<String> ids) retryItems = _defaultRetryItems,
    Future<LocalPhoneBackupSnapshot?> Function()? readLocalPhone,
    Future<List<BackupStatusPhotoRecord>?> Function()? readLocalRecords,
    Future<DeviceLibrary?> Function({bool prompt}) readLibrary =
        readDevicePhotoLibrary,
    Future<String> Function() deviceId = BackupDeviceIdentity.id,
    String Function() platform = _defaultPlatform,
    DateTime Function() now = DateTime.now,
    Duration rescanInterval = const Duration(hours: 24),
  }) : _listStatus = listStatus,
       _reportLibrary = reportLibrary,
       _forgetDevice = forgetDevice,
       _checkHashes = checkHashes,
       _retryItems = retryItems,
       _readLocalPhone = readLocalPhone,
       _readLocalRecords = readLocalRecords,
       _readLibrary = readLibrary,
       _deviceId = deviceId,
       _platformOf = platform,
       _now = now,
       _rescanInterval = rescanInterval;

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
  final Future<BackupHashesResult> Function(
    Iterable<String> hashes, {
    void Function(int checked, int total)? onProgress,
  })
  _checkHashes;
  final Future<void> Function(List<String> ids) _retryItems;
  final Future<LocalPhoneBackupSnapshot?> Function()? _readLocalPhone;
  final Future<List<BackupStatusPhotoRecord>?> Function()? _readLocalRecords;
  final Future<DeviceLibrary?> Function({bool prompt}) _readLibrary;
  final Future<String> Function() _deviceId;
  final String Function() _platformOf;
  final DateTime Function() _now;
  final Duration _rescanInterval;

  static String _defaultPlatform() => BackupDeviceIdentity.platform;

  static Future<BackupHashesResult> _defaultCheckHashes(
    Iterable<String> hashes, {
    void Function(int checked, int total)? onProgress,
  }) => PhotoHashesService.knownHashesStatusBatched(
    hashes,
    onProgress: onProgress,
  );

  static Future<void> _defaultRetryItems(List<String> ids) =>
      PhoneBackupController.instance.retry(ids);

  List<BackupStatusDeviceItem> _devices = const [];
  List<BackupStatusLibraryItem> _libraries = const [];
  List<BackupStatusNotYetItem> _notYetItems = const [];
  BackupLibrarySummary _library = const BackupLibrarySummary();
  final Map<String, BackupStatusPhotoRecord> _records = {};
  final Set<String> _retryingIds = {};
  String? _selectedLibraryId;
  BackupStatusCheckProgress? _checkProgress;
  BackupHashesResult _lastHashesResult = BackupHashesResult.empty;
  int? _lastVerifiedEpoch;
  DateTime? _lastVerifiedAt;
  LocalPhoneBackupSnapshot? _lastLocalSnapshot;
  String? _lastDeviceId;
  String? _lastPlatform;
  List<PhotoBackupDevice> _lastRemoteDevices = const [];
  bool _isLoading = false;
  Object? _error;
  String _errorAction = '';
  String? _forgettingId;

  /// Plain-English per-device status items, this device first.
  List<BackupStatusDeviceItem> get devices => _devices;

  /// Per-library and shared-album status cards for this phone and account.
  List<BackupStatusLibraryItem> get libraries => _libraries;

  /// Plain-English "not yet" items (filtered by [selectedLibraryId] when set),
  /// each carrying a plain reason and retry state.
  List<BackupStatusNotYetItem> get notYetItems => _notYetItems;

  /// Currently selected library filter id, or null for all libraries.
  String? get selectedLibraryId => _selectedLibraryId;

  /// Heading shown above [notYetItems].
  String get notYetTitle {
    final selected = _selectedLibraryId;
    if (selected == null) return 'Not yet on your Quark';
    for (final lib in _libraries) {
      if (lib.id == selected) return 'Not yet in ${lib.name}';
    }
    return 'Not yet on your Quark';
  }

  /// Account-level library index, per-library buckets, and offline-drive
  /// summary from the server.
  BackupLibrarySummary get library => _library;

  /// Plain-English progress message while checking a large library in batches,
  /// or null when idle. Shown instead of an indeterminate spinner.
  String? get progressMessage => _checkProgress?.message;

  /// Determinate completion fraction in `[0.0, 1.0]` accompanying
  /// [progressMessage], or null when idle.
  double? get progressFraction => _checkProgress?.fraction;

  /// Last hash-epoch verified against `POST /api/v0/photos/known-hashes`.
  int? get lastVerifiedEpoch => _lastVerifiedEpoch;

  /// Plain-English notice when the Quark's background hash index pass is still
  /// running, or null once complete.
  String? get indexNotice => backupStatusIndexProgressMessage(_library);

  /// Whether a load is currently in flight.
  bool get isLoading => _isLoading;

  /// Failure from the last load, retry, or removal, worded by
  /// `Errors.backupStatus`.
  Object? get error => _error;

  /// Bare verb phrase for `Errors.backupStatus`.
  String get errorAction => _errorAction;

  /// Device id currently being removed, or null.
  String? get forgettingId => _forgettingId;

  /// Toggles filtering [notYetItems] by [libraryId]. Tapping the already
  /// selected library clears the filter.
  void selectLibrary(String? libraryId) {
    _selectedLibraryId = _selectedLibraryId == libraryId ? null : libraryId;
    _rebuildDerivedState();
    notifyListeners();
  }

  /// Replaces the local tracked photo records and recomputes per-library
  /// counts and the "not yet" list immediately without a network rescan.
  void setLocalRecords(Iterable<BackupStatusPhotoRecord> records) {
    _records
      ..clear()
      ..addEntries(records.map((r) => MapEntry(r.id, r)));
    _rebuildDerivedState();
    notifyListeners();
  }

  /// Adds a newly captured local photo to its library and recomputes status
  /// immediately without re-checking existing hashes.
  void applyLocalAdd(BackupStatusPhotoRecord record) {
    _records[record.id] = record;
    _rebuildDerivedState();
    notifyListeners();
  }

  /// Marks an existing local photo as edited on the phone (moving it from safe
  /// to "not yet" with `"File changed since upload"`) and recomputes status
  /// immediately without a full rescan.
  void applyLocalEdit(
    String id, {
    required DateTime modified,
    required String newSha256,
  }) {
    final existing = _records[id];
    if (existing == null) return;
    _records[id] = existing.copyWith(
      sha256: newSha256,
      modified: modified,
      uploadedSha256: existing.uploadedSha256 ?? existing.sha256,
      uploadedModified: existing.uploadedModified ?? existing.modified,
      isSafe: false,
      removedOnQuark: false,
      clearFailure: true,
    );
    _rebuildDerivedState();
    notifyListeners();
  }

  /// Removes a photo deleted on the phone (or freed up) and recomputes
  /// per-library and per-device counts immediately without a full rescan.
  void applyLocalDelete(String id) {
    if (_records.remove(id) == null) return;
    _retryingIds.remove(id);
    _rebuildDerivedState();
    notifyListeners();
  }

  /// Applies Quark-side deletions for [deletedHashes] immediately without a
  /// full rescan, marking matching records `"Deleted on your Quark"`.
  void applyQuarkDelete(Set<String> deletedHashes, {int? newHashEpoch}) {
    if (deletedHashes.isEmpty) return;
    var changed = false;
    for (final entry in _records.entries.toList()) {
      final record = entry.value;
      final matchesHash =
          deletedHashes.contains(record.sha256) ||
          (record.uploadedSha256 != null &&
              deletedHashes.contains(record.uploadedSha256));
      if (!matchesHash) continue;
      _records[entry.key] = record.copyWith(
        isSafe: false,
        removedOnQuark: true,
      );
      changed = true;
    }
    if (newHashEpoch != null &&
        (_lastVerifiedEpoch == null || newHashEpoch > _lastVerifiedEpoch!)) {
      _lastVerifiedEpoch = newHashEpoch;
    }
    if (changed) {
      _rebuildDerivedState();
      notifyListeners();
    }
  }

  /// Applies Quark-side trash restores for [restoredHashes] immediately
  /// without a full rescan, returning unchanged items to safe.
  void applyQuarkRestore(Set<String> restoredHashes, {int? newHashEpoch}) {
    if (restoredHashes.isEmpty) return;
    var changed = false;
    for (final entry in _records.entries.toList()) {
      final record = entry.value;
      if (!restoredHashes.contains(record.sha256)) continue;
      _records[entry.key] = record.copyWith(
        isSafe: true,
        removedOnQuark: false,
        uploadedSha256: record.sha256,
        uploadedModified: record.modified,
        clearFailure: true,
      );
      changed = true;
    }
    if (newHashEpoch != null &&
        (_lastVerifiedEpoch == null || newHashEpoch > _lastVerifiedEpoch!)) {
      _lastVerifiedEpoch = newHashEpoch;
    }
    if (changed) {
      _rebuildDerivedState();
      notifyListeners();
    }
  }

  /// Confirms that a Quark-side edit preserving [originalSha256] keeps
  /// matching phone items safe without flagging `"Deleted on your Quark"`.
  void applyQuarkEdit({required String originalSha256, int? newHashEpoch}) {
    var changed = false;
    for (final entry in _records.entries.toList()) {
      final record = entry.value;
      if (record.sha256 != originalSha256) continue;
      if (!record.isSafe || record.removedOnQuark) {
        _records[entry.key] = record.copyWith(
          isSafe: true,
          removedOnQuark: false,
          uploadedSha256: originalSha256,
          uploadedModified: record.modified,
          clearFailure: true,
        );
        changed = true;
      }
    }
    if (newHashEpoch != null &&
        (_lastVerifiedEpoch == null || newHashEpoch > _lastVerifiedEpoch!)) {
      _lastVerifiedEpoch = newHashEpoch;
    }
    if (changed) {
      _rebuildDerivedState();
      notifyListeners();
    }
  }

  /// Checks which of [hashes] are safely stored on the Quark using bounded
  /// batches, emitting a plain-English [progressMessage] across batches.
  ///
  /// When [force] is false and [serverEpoch] matches [lastVerifiedEpoch]
  /// within the rescan interval (default 24 hours), returns the cached result
  /// without issuing any `known-hashes` requests.
  Future<BackupHashesResult> verifyHashes(
    Iterable<String> hashes, {
    int? serverEpoch,
    bool force = false,
  }) async {
    final now = _now();
    if (!force &&
        serverEpoch != null &&
        _lastVerifiedEpoch == serverEpoch &&
        _lastVerifiedAt != null &&
        now.difference(_lastVerifiedAt!) < _rescanInterval) {
      return _lastHashesResult;
    }

    try {
      final res = await _checkHashes(
        hashes,
        onProgress: (checked, total) {
          _checkProgress = BackupStatusCheckProgress(
            checked: checked,
            total: total,
            message: backupStatusProgressMessage(checked, total),
          );
          notifyListeners();
        },
      );
      _lastHashesResult = res;
      _lastVerifiedEpoch = res.hashEpoch;
      _lastVerifiedAt = _now();
      return res;
    } finally {
      if (_checkProgress != null) {
        _checkProgress = null;
        notifyListeners();
      }
    }
  }

  /// Reconciles tracked local records against the Quark, skipping the network
  /// sweep when [serverEpoch] matches [lastVerifiedEpoch] within the rescan
  /// interval unless [force] is true.
  Future<bool> reconcileRecords({int? serverEpoch, bool force = false}) async {
    if (_records.isEmpty) return false;
    final now = _now();
    if (!force &&
        serverEpoch != null &&
        _lastVerifiedEpoch == serverEpoch &&
        _lastVerifiedAt != null &&
        now.difference(_lastVerifiedAt!) < _rescanInterval) {
      return false;
    }

    final hashes = [
      for (final record in _records.values)
        if (record.sha256.isNotEmpty) record.sha256,
    ];
    if (hashes.isEmpty) return false;

    final res = await verifyHashes(
      hashes,
      serverEpoch: serverEpoch,
      force: force,
    );
    for (final entry in _records.entries.toList()) {
      final record = entry.value;
      if (record.sha256.isEmpty) continue;
      if (res.known.contains(record.sha256)) {
        _records[entry.key] = record.copyWith(
          isSafe: true,
          removedOnQuark: false,
          waitingForDrive: false,
          waitingForWifi: false,
          uploadedSha256: record.sha256,
          uploadedModified: record.modified,
          clearFailure: true,
        );
      } else if (res.unavailable.contains(record.sha256)) {
        _records[entry.key] = record.copyWith(
          waitingForDrive: true,
          removedOnQuark: false,
        );
      } else if (res.indexComplete && record.uploadedSha256 == record.sha256) {
        _records[entry.key] = record.copyWith(
          isSafe: false,
          removedOnQuark: true,
          waitingForDrive: false,
        );
      }
    }
    _rebuildDerivedState();
    notifyListeners();
    return true;
  }

  /// Retries one item in [notYetItems] by [id].
  Future<void> retryItem(String id) => _retryIds([id]);

  /// Retries every retryable item currently shown in [notYetItems].
  Future<void> retryAllNotYet() {
    final ids = [
      for (final item in _notYetItems)
        if (item.canRetry && !item.isRetrying) item.id,
    ];
    return _retryIds(ids);
  }

  Future<void> _retryIds(List<String> ids) async {
    final todo = [
      for (final id in ids)
        if (!_retryingIds.contains(id)) id,
    ];
    if (todo.isEmpty) return;
    _retryingIds.addAll(todo);
    _rebuildDerivedState();
    notifyListeners();
    try {
      await _retryItems(todo);
      for (final id in todo) {
        final existing = _records[id];
        if (existing != null) {
          _records[id] = existing.copyWith(
            isSafe: true,
            removedOnQuark: false,
            waitingForWifi: false,
            waitingForDrive: false,
            uploading: false,
            uploadedSha256: existing.sha256,
            uploadedModified: existing.modified,
            clearFailure: true,
          );
        }
      }
      _error = null;
    } catch (e) {
      _error = e;
      _errorAction = todo.length == 1
          ? 'retry that photo'
          : 'retry those photos';
    } finally {
      _retryingIds.removeAll(todo);
      _rebuildDerivedState();
      notifyListeners();
    }
  }

  /// Publishes this phone's reconciled snapshot (when available) and loads
  /// every device's and library's status from the Quark.
  Future<void> load({bool forceRescan = false}) async {
    _isLoading = true;
    notifyListeners();
    try {
      final id = await _deviceId();
      final platform = _platformOf();
      _lastDeviceId = id;
      _lastPlatform = platform;

      final localRecords = _readLocalRecords == null
          ? null
          : await _quietly(_readLocalRecords);
      if (localRecords != null) {
        _records
          ..clear()
          ..addEntries(localRecords.map((r) => MapEntry(r.id, r)));
      }

      final local = _readLocalPhone == null
          ? null
          : await _quietly(_readLocalPhone);
      _lastLocalSnapshot = local;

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
      _lastRemoteDevices = response.devices;

      if (_records.isNotEmpty) {
        await reconcileRecords(
          serverEpoch: response.library.hashEpoch,
          force: forceRescan,
        );
      }

      _rebuildDerivedState();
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
      _lastRemoteDevices = [
        for (final device in _lastRemoteDevices)
          if (device.id != id) device,
      ];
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

  void _rebuildDerivedState() {
    _rebuildLibraries();
    _rebuildNotYetItems();
    _rebuildDevices();
  }

  void _rebuildLibraries() {
    final grouped = <String, List<BackupStatusPhotoRecord>>{};
    final meta = <String, ({String name, BackupLibraryKind kind})>{};
    for (final record in _records.values) {
      grouped.putIfAbsent(record.libraryId, () => []).add(record);
      meta.putIfAbsent(
        record.libraryId,
        () => (name: record.libraryName, kind: record.libraryKind),
      );
    }

    final bucketOwners = <String, String>{
      for (final bucket in _library.libraries) bucket.id: bucket.ownerUsername,
    };

    final built = <BackupStatusLibraryItem>[];
    final seen = <String>{};

    for (final entry in grouped.entries) {
      final info = meta[entry.key]!;
      seen.add(entry.key);
      built.add(
        backupStatusLibraryItemFromRecords(
          id: entry.key,
          name: info.name,
          kind: info.kind,
          records: entry.value,
          ownerUsername: bucketOwners[entry.key] ?? '',
          selected: _selectedLibraryId == entry.key,
        ),
      );
    }

    for (final bucket in _library.libraries) {
      if (seen.contains(bucket.id)) continue;
      built.add(
        backupStatusLibraryItemFromBucket(
          bucket,
          selected: _selectedLibraryId == bucket.id,
        ),
      );
    }

    _libraries = built;
    if (_selectedLibraryId != null &&
        !_libraries.any((l) => l.id == _selectedLibraryId)) {
      _selectedLibraryId = null;
    }
  }

  void _rebuildNotYetItems() {
    final filter = _selectedLibraryId;
    final items = <BackupStatusNotYetItem>[];
    for (final record in _records.values) {
      if (record.isSafe) continue;
      if (filter != null && record.libraryId != filter) continue;
      final reason = backupStatusNotYetReasonOf(record);
      final canRetry =
          reason != BackupNotYetReason.waitingOnICloud &&
          reason != BackupNotYetReason.uploading;
      items.add(
        BackupStatusNotYetItem(
          id: record.id,
          title: record.fileName.isNotEmpty ? record.fileName : record.id,
          reason: Errors.backupStatusNotYetReason(reason),
          libraryName: record.libraryName,
          canRetry: canRetry,
          isRetrying: _retryingIds.contains(record.id),
        ),
      );
    }
    _notYetItems = items;
  }

  void _rebuildDevices() {
    final id = _lastDeviceId;
    final platform = _lastPlatform;
    if (id == null || platform == null) return;

    final now = _now();
    final items = <BackupStatusDeviceItem>[];
    final local = _lastLocalSnapshot;

    if (local != null) {
      final hasRecords = _records.isNotEmpty;
      final libraryCount = hasRecords ? _records.length : local.libraryCount;
      final safeCount = hasRecords
          ? _records.values.where((r) => r.isSafe).length
          : local.safeCount;
      final pendingCount = hasRecords
          ? libraryCount - safeCount
          : local.pendingCount;
      final failedCount = hasRecords
          ? _records.values
                .where((r) => !r.isSafe && r.failureReason != null)
                .length
          : local.failedCount;
      final waitingICloudCount = hasRecords
          ? _records.values.where((r) => !r.isSafe && r.waitingOnICloud).length
          : local.waitingICloudCount;
      final removedCount = hasRecords
          ? _records.values.where((r) => !r.isSafe && r.removedOnQuark).length
          : local.removedOnQuarkCount;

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
        libraryCount: libraryCount,
        safeCount: safeCount,
        pendingCount: pendingCount,
        failedCount: failedCount,
        waitingICloudCount: waitingICloudCount,
        removedOnQuarkCount: removedCount,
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
      for (final device in _lastRemoteDevices) {
        final isMine = device.id == id;
        if (isMine != mine) continue;
        if (isMine && local != null) continue;
        items.add(
          backupStatusItemFromDevice(device, isThisDevice: isMine, now: now),
        );
      }
    }

    _devices = items;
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
