import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/backup_status.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/services/backup_device_identity.dart';
import 'package:quark/services/device_photo_library.dart';
import 'package:quark/services/photo_backup_service.dart';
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
    this.libraryId = 'personal',
    this.libraryName = 'Personal library',
    this.libraryKind = BackupLibraryKind.personal,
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

  /// Destination library identifier for automatic phone backup (`"personal"` or
  /// `"shared_library"`).
  final String libraryId;

  /// Plain-English destination library name.
  final String libraryName;

  /// Category of the destination library.
  final BackupLibraryKind libraryKind;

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

typedef _LocalPhoneScanner =
    Future<LocalPhoneBackupSnapshot?> Function({
      required bool reconcile,
      void Function(int checked, int total)? onProgress,
    });

/// Coordinates per-phone, per-library, and not-yet photo backup status in
/// plain words (#3701, #6026): delegates hash reconciliation to
/// [PhoneBackupController], forwards bounded batch-check progress, preserves
/// full safe and pending counts alongside pending records, builds the
/// per-library view across personal/shared libraries and shared albums, and
/// retries not-yet items without marking unconfirmed uploads safe.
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
    Future<Set<String>> Function(List<String> ids) retryItems =
        _defaultRetryItems,
    Future<LocalPhoneBackupSnapshot?> Function()? readLocalPhone,
    Future<List<BackupStatusPhotoRecord>?> Function()? readLocalRecords,
    Future<DeviceLibrary?> Function({bool prompt}) readLibrary =
        readDevicePhotoLibrary,
    Future<void> Function()? changeAllowedPhotos,
    Future<String> Function() deviceId = BackupDeviceIdentity.id,
    String Function() platform = _defaultPlatform,
    DateTime Function() now = DateTime.now,
  }) : this._(
         listStatus: listStatus,
         reportLibrary: reportLibrary,
         forgetDevice: forgetDevice,
         retryItems: retryItems,
         scanLocalPhone: readLocalPhone == null
             ? null
             : ({required reconcile, onProgress}) => readLocalPhone(),
         readLocalRecords: readLocalRecords,
         readLibrary: readLibrary,
         changeAllowedPhotos: changeAllowedPhotos,
         deviceId: deviceId,
         platform: platform,
         now: now,
       );

  /// Creates a controller wired directly to a live [PhoneBackupController] so
  /// library reconciliation, batch progress, pending records, and confirmed
  /// retries share one source of truth (#6026).
  factory BackupStatusController.forPhone(
    PhoneBackupController phone, {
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
    Future<DeviceLibrary?> Function({bool prompt}) readLibrary =
        readDevicePhotoLibrary,
    Future<String> Function() deviceId = BackupDeviceIdentity.id,
    String Function() platform = _defaultPlatform,
    DateTime Function() now = DateTime.now,
  }) => BackupStatusController._(
    phone: phone,
    listStatus: listStatus,
    reportLibrary: reportLibrary,
    forgetDevice: forgetDevice,
    retryItems: (ids) => _retryOnPhone(phone, ids),
    scanLocalPhone: ({required reconcile, onProgress}) =>
        _scanPhone(phone, reconcile: reconcile, onProgress: onProgress),
    readLocalRecords: () async => _pendingRecordsFromPhone(phone),
    readLibrary: readLibrary,
    changeAllowedPhotos: phone.changeAllowedPhotos,
    deviceId: deviceId,
    platform: platform,
    now: now,
  );

  BackupStatusController._({
    required Future<BackupDevicesStatusResponse> Function() listStatus,
    required Future<void> Function(
      String id,
      String platform,
      DeviceLibrary? library, {
      String? label,
      bool? backupEnabled,
      String? targetSerial,
      DateTime? lastFinishedAt,
    })
    reportLibrary,
    required Future<void> Function(String id) forgetDevice,
    required Future<Set<String>> Function(List<String> ids) retryItems,
    required _LocalPhoneScanner? scanLocalPhone,
    required Future<List<BackupStatusPhotoRecord>?> Function()?
    readLocalRecords,
    required Future<DeviceLibrary?> Function({bool prompt}) readLibrary,
    required Future<void> Function()? changeAllowedPhotos,
    required Future<String> Function() deviceId,
    required String Function() platform,
    required DateTime Function() now,
    PhoneBackupController? phone,
  }) : _phone = phone,
       _listStatus = listStatus,
       _reportLibrary = reportLibrary,
       _forgetDevice = forgetDevice,
       _retryItems = retryItems,
       _scanLocalPhone = scanLocalPhone,
       _readLocalRecords = readLocalRecords,
       _readLibrary = readLibrary,
       _changeAllowedPhotos = changeAllowedPhotos,
       _deviceId = deviceId,
       _platformOf = platform,
       _now = now {
    _phone?.addListener(_onPhoneChanged);
  }

  final PhoneBackupController? _phone;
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
  final Future<Set<String>> Function(List<String> ids) _retryItems;
  final _LocalPhoneScanner? _scanLocalPhone;
  final Future<List<BackupStatusPhotoRecord>?> Function()? _readLocalRecords;
  final Future<DeviceLibrary?> Function({bool prompt}) _readLibrary;
  final Future<void> Function()? _changeAllowedPhotos;
  final Future<String> Function() _deviceId;
  final String Function() _platformOf;
  final DateTime Function() _now;

  static String _defaultPlatform() => BackupDeviceIdentity.platform;

  static Future<Set<String>> _defaultRetryItems(List<String> ids) =>
      _retryOnPhone(PhoneBackupController.instance, ids);

  static Future<Set<String>> _retryOnPhone(
    PhoneBackupController phone,
    List<String> ids,
  ) async {
    await phone.retry(ids);
    return phone.backedUpIds(ids);
  }

  static Future<LocalPhoneBackupSnapshot?> _scanPhone(
    PhoneBackupController phone, {
    required bool reconcile,
    void Function(int checked, int total)? onProgress,
  }) async {
    if (!phone.isSupported) return null;
    await phone.load();
    if (reconcile ||
        (phone.pending == null &&
            phone.photoAccess != PhoneBackupAccess.denied)) {
      await phone.checkLibrary(reconcile: reconcile, onProgress: onProgress);
    }
    return _snapshotFromPhone(phone);
  }

  static LocalPhoneBackupSnapshot? _snapshotFromPhone(
    PhoneBackupController phone,
  ) {
    if (!phone.isSupported) return null;
    final pending = phone.pending;
    final total = phone.listedCount ?? phone.status.total;
    final pendingCount = pending?.length ?? 0;
    final removedCount = pending == null
        ? 0
        : pending
              .where((p) => p.state == PhoneBackupItemState.removedFromQuark)
              .length;
    final waitingICloudCount = pending == null
        ? phone.status.waitingOnICloud
        : pending
              .where((p) => p.state == PhoneBackupItemState.waitingOnICloud)
              .length;
    final safeCount = total >= pendingCount ? total - pendingCount : 0;
    final isShared = phone.settings.toSharedLibrary;
    final driveOffline =
        phone.hasUnavailableDrive ||
        (!isShared &&
            phone.status.phase == PhoneBackupPhase.needsDevice &&
            (phone.settings.serial ?? '').isNotEmpty);
    return LocalPhoneBackupSnapshot(
      label: phone.settings.phoneName,
      backupEnabled: phone.settings.enabled,
      access: backupLibraryAccessFromPhone(phone.photoAccess),
      libraryId: isShared ? 'shared_library' : 'personal',
      libraryName: isShared ? 'Shared library' : 'Personal library',
      libraryKind: isShared
          ? BackupLibraryKind.sharedLibrary
          : BackupLibraryKind.personal,
      libraryCount: total,
      safeCount: safeCount,
      pendingCount: pendingCount,
      targetSerial: phone.settings.serial ?? '',
      targetDriveName: phone.deviceName,
      targetDriveOnline: !driveOffline,
      isUploading: phone.isRunning,
      failedCount: phone.failures.length,
      waitingICloudCount: waitingICloudCount,
      removedOnQuarkCount: removedCount,
      newestSafeAt: phone.newestCapture,
      lastFinishedAt: phone.lastFinishedAt,
      isQuarkUnverified: phone.isQuarkUnverified,
    );
  }

  static List<BackupStatusPhotoRecord>? _pendingRecordsFromPhone(
    PhoneBackupController phone,
  ) {
    if (!phone.isSupported) return null;
    final pending = phone.pending;
    if (pending == null) return null;
    if (pending.isEmpty) return const [];
    final isShared = phone.settings.toSharedLibrary;
    final libraryId = isShared ? 'shared_library' : 'personal';
    final libraryName = isShared ? 'Shared library' : 'Personal library';
    final libraryKind = isShared
        ? BackupLibraryKind.sharedLibrary
        : BackupLibraryKind.personal;
    final waitingWifi = phone.status.phase == PhoneBackupPhase.waitingForWifi;
    final driveOffline =
        phone.hasUnavailableDrive ||
        (!isShared &&
            phone.status.phase == PhoneBackupPhase.needsDevice &&
            (phone.settings.serial ?? '').isNotEmpty);
    return [
      for (final item in pending)
        _recordFromPendingItem(
          phone,
          item,
          libraryId: libraryId,
          libraryName: libraryName,
          libraryKind: libraryKind,
          waitingWifi: waitingWifi,
          driveOffline: driveOffline,
        ),
    ];
  }

  static BackupStatusPhotoRecord _recordFromPendingItem(
    PhoneBackupController phone,
    PhoneBackupPending item, {
    required String libraryId,
    required String libraryName,
    required BackupLibraryKind libraryKind,
    required bool waitingWifi,
    required bool driveOffline,
  }) {
    final entry = phone.mainLedgerEntry(item.asset.id);
    final sameModified = entry != null && entry.modified == item.asset.modified;
    final editedSinceUpload =
        entry != null && !entry.removedOnQuark && !sameModified;
    return BackupStatusPhotoRecord(
      id: item.asset.id,
      libraryId: libraryId,
      libraryName: libraryName,
      libraryKind: libraryKind,
      fileName: item.failure?.name.isNotEmpty == true
          ? item.failure!.name
          : item.asset.id,
      sha256: sameModified ? entry.sha256 : '',
      uploadedSha256: (sameModified || editedSinceUpload) ? entry.sha256 : null,
      uploadedModified: (sameModified || editedSinceUpload)
          ? entry.modified
          : null,
      modified: item.asset.modified,
      isSafe: false,
      removedOnQuark: item.state == PhoneBackupItemState.removedFromQuark,
      waitingOnICloud: item.state == PhoneBackupItemState.waitingOnICloud,
      waitingForWifi: waitingWifi && item.state == PhoneBackupItemState.waiting,
      waitingForDrive: driveOffline,
      uploading: item.state == PhoneBackupItemState.uploading,
      failureReason: item.failure?.reason,
    );
  }

  List<BackupStatusDeviceItem> _devices = const [];
  List<BackupStatusLibraryItem> _libraries = const [];
  List<BackupStatusNotYetItem> _notYetItems = const [];
  BackupLibrarySummary _library = const BackupLibrarySummary();
  final Map<String, BackupStatusPhotoRecord> _records = {};
  final Set<String> _retryingIds = {};
  bool _hasLocalRecords = false;
  int _untrackedSafeCount = 0;
  String? _selectedLibraryId;
  BackupStatusCheckProgress? _checkProgress;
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

  @override
  void dispose() {
    _phone?.removeListener(_onPhoneChanged);
    super.dispose();
  }

  void _onPhoneChanged() {
    final phone = _phone;
    if (phone == null ||
        !phone.isSupported ||
        !phone.isLoaded ||
        _isLoading ||
        _retryingIds.isNotEmpty ||
        _lastDeviceId == null) {
      return;
    }
    _applyLocalState(
      _snapshotFromPhone(phone),
      _pendingRecordsFromPhone(phone),
    );
    _rebuildDerivedState();
    notifyListeners();
  }

  /// Toggles filtering [notYetItems] by [libraryId]. Tapping the already
  /// selected library clears the filter.
  void selectLibrary(String? libraryId) {
    _selectedLibraryId = _selectedLibraryId == libraryId ? null : libraryId;
    _rebuildDerivedState();
    notifyListeners();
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

  /// Retries every failed item on this phone (invoked from the device card's
  /// **Retry all** action).
  Future<void> retryFailed() {
    final ids = _hasLocalRecords
        ? [
            for (final record in _records.values)
              if (!record.isSafe && record.failureReason != null) record.id,
          ]
        : [
            for (final failure
                in _phone?.failures ?? const <PhoneBackupFailure>[])
              failure.assetId,
          ];
    if (ids.isNotEmpty) return _retryIds(ids);
    return retryAllNotYet();
  }

  /// Runs backup for pending items on this phone (or a full catch-up run when
  /// 0 items are pending on a stale phone) and refreshes status afterward.
  Future<void> backUpNow() async {
    final ids = _hasLocalRecords
        ? [
            for (final record in _records.values)
              if (!record.isSafe && !record.uploading) record.id,
          ]
        : [
            for (final item in _phone?.pending ?? const <PhoneBackupPending>[])
              item.asset.id,
          ];
    if (ids.isNotEmpty) {
      await _retryIds(ids);
      return;
    }
    final phone = _phone;
    if (phone != null) {
      await phone.run();
      await _loadLocalPhoneState(reconcile: false);
      _rebuildDerivedState();
      notifyListeners();
    }
  }

  /// Opens the OS limited-photo picker and reloads status afterward.
  Future<void> changeAllowedPhotos() async {
    final change = _changeAllowedPhotos;
    if (change == null) return;
    await change();
    await load();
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
      final confirmedSafe = await _retryItems(todo);
      final local = await _loadLocalPhoneState(reconcile: false);
      for (final id in confirmedSafe) {
        final existing = _records[id];
        if (existing != null && !existing.isSafe) {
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
      if (local != null &&
          confirmedSafe.isNotEmpty &&
          _lastDeviceId != null &&
          _lastPlatform != null) {
        await _reportLocalPhone(_lastDeviceId!, _lastPlatform!, local);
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
  Future<void> load() async {
    _isLoading = true;
    notifyListeners();
    try {
      final id = await _deviceId();
      final platform = _platformOf();
      _lastDeviceId = id;
      _lastPlatform = platform;

      final local = await _loadLocalPhoneState(reconcile: true);

      if (local != null) {
        await _reportLocalPhone(id, platform, local);
      } else {
        final legacyLibrary = await _quietly(() => _readLibrary(prompt: true));
        if (legacyLibrary != null) {
          await _quietly(() => _reportLibrary(id, platform, legacyLibrary));
        }
      }

      final response = await _listStatus();
      _library = response.library;
      _lastRemoteDevices = response.devices;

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

  void _onCheckProgress(int checked, int total) {
    _checkProgress = BackupStatusCheckProgress(
      checked: checked,
      total: total,
      message: backupStatusProgressMessage(checked, total),
    );
    notifyListeners();
  }

  Future<LocalPhoneBackupSnapshot?> _loadLocalPhoneState({
    required bool reconcile,
  }) async {
    final scanPhone = _scanLocalPhone;
    LocalPhoneBackupSnapshot? local;
    if (scanPhone != null) {
      try {
        local = await _quietly(
          () => scanPhone(
            reconcile: reconcile,
            onProgress: reconcile ? _onCheckProgress : null,
          ),
        );
      } finally {
        if (_checkProgress != null) {
          _checkProgress = null;
          notifyListeners();
        }
      }
    }
    final localRecords = _readLocalRecords == null
        ? null
        : await _quietly(_readLocalRecords);
    _applyLocalState(local, localRecords);
    return local;
  }

  void _applyLocalState(
    LocalPhoneBackupSnapshot? local,
    List<BackupStatusPhotoRecord>? localRecords,
  ) {
    _lastLocalSnapshot = local;
    if (localRecords != null) {
      _hasLocalRecords = true;
      _records
        ..clear()
        ..addEntries(localRecords.map((r) => MapEntry(r.id, r)));
      final recordsSafe = localRecords.where((r) => r.isSafe).length;
      _untrackedSafeCount = local == null
          ? 0
          : math.max(0, local.safeCount - recordsSafe);
    } else {
      _hasLocalRecords = false;
      _records.clear();
      _untrackedSafeCount = local?.safeCount ?? 0;
    }
  }

  ({
    int libraryCount,
    int safeCount,
    int pendingCount,
    int failedCount,
    int waitingICloudCount,
    int removedCount,
  })
  _effectiveLocalCounts(LocalPhoneBackupSnapshot local) {
    if (!_hasLocalRecords) {
      return (
        libraryCount: local.libraryCount,
        safeCount: local.safeCount,
        pendingCount: local.pendingCount,
        failedCount: local.failedCount,
        waitingICloudCount: local.waitingICloudCount,
        removedCount: local.removedOnQuarkCount,
      );
    }
    final recordsSafe = _records.values.where((r) => r.isSafe).length;
    final pendingCount = _records.length - recordsSafe;
    final safeCount = _untrackedSafeCount + recordsSafe;
    return (
      libraryCount: safeCount + pendingCount,
      safeCount: safeCount,
      pendingCount: pendingCount,
      failedCount: _records.values
          .where((r) => !r.isSafe && r.failureReason != null)
          .length,
      waitingICloudCount: _records.values
          .where((r) => !r.isSafe && r.waitingOnICloud)
          .length,
      removedCount: _records.values
          .where((r) => !r.isSafe && r.removedOnQuark)
          .length,
    );
  }

  Future<void> _reportLocalPhone(
    String id,
    String platform,
    LocalPhoneBackupSnapshot local,
  ) {
    final counts = _effectiveLocalCounts(local);
    return _quietly(
      () => _reportLibrary(
        id,
        platform,
        DeviceLibrary(
          access: local.access,
          count: counts.libraryCount,
          safeCount: counts.safeCount,
          pendingCount: counts.pendingCount,
          failedCount: counts.failedCount,
          waitingICloudCount: counts.waitingICloudCount,
          removedOnQuarkCount: counts.removedCount,
          newestAt: local.newestAt,
          newestSafeAt: local.newestSafeAt,
        ),
        label: local.label,
        backupEnabled: local.backupEnabled,
        targetSerial: local.targetSerial,
        lastFinishedAt: local.lastFinishedAt,
      ),
    );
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

    final local = _lastLocalSnapshot;
    if (_hasLocalRecords &&
        local != null &&
        _untrackedSafeCount > 0 &&
        !grouped.containsKey(local.libraryId)) {
      grouped[local.libraryId] = const [];
      meta[local.libraryId] = (
        name: local.libraryName,
        kind: local.libraryKind,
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
      final baseSafeCount = (local != null && entry.key == local.libraryId)
          ? _untrackedSafeCount
          : 0;
      built.add(
        backupStatusLibraryItemFromRecords(
          id: entry.key,
          name: info.name,
          kind: info.kind,
          records: entry.value,
          baseSafeCount: baseSafeCount,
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
      final counts = _effectiveLocalCounts(local);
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
        libraryCount: counts.libraryCount,
        safeCount: counts.safeCount,
        pendingCount: counts.pendingCount,
        failedCount: counts.failedCount,
        waitingICloudCount: counts.waitingICloudCount,
        removedOnQuarkCount: counts.removedCount,
        lastFinishedAt: local.lastFinishedAt?.toLocal(),
        libraryNewestAt: local.newestAt,
        newestSafeAt: local.newestSafeAt,
        isQuarkUnverified: local.isQuarkUnverified,
      );
      items.add(verdict.asDevice(id: id, name: name, isThisDevice: true));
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
