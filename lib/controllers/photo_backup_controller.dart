import 'package:flutter/foundation.dart';
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/services/backup_device_identity.dart';
import 'package:quark/services/device_photo_library.dart';
import 'package:quark/services/photo_backup_service.dart';
import 'package:quark/utils/photo_backup_status.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Everything the photo backup page shows and does (#3569): the account's
/// devices, what the Quark can say about each, and removing one.
///
/// A [load] first reads this device's own photo library, where the platform
/// allows it, and tells the Quark, so the device is listed and compared even
/// before it has copied anything. A device that cannot read its library is
/// not registered by looking at the page; it appears once it uploads. If this
/// device reported a library before and can no longer read it, the old report
/// is cleared rather than left to look current. A failed report is not an
/// error: the list still loads, and shows when the library was last checked.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class PhotoBackupController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  PhotoBackupController({
    Future<List<PhotoBackupDevice>> Function() listDevices =
        PhotoBackupService.list,
    Future<void> Function(String id, String platform, DeviceLibrary? library)
        reportLibrary =
        PhotoBackupService.reportLibrary,
    Future<void> Function(String id) forgetDevice = PhotoBackupService.forget,
    Future<DeviceLibrary?> Function({bool prompt}) readLibrary =
        readDevicePhotoLibrary,
    Future<String> Function() deviceId = BackupDeviceIdentity.id,
    String Function() platform = _platform,
    DateTime Function() now = DateTime.now,
  }) : _listDevices = listDevices,
       _reportLibrary = reportLibrary,
       _forgetDevice = forgetDevice,
       _readLibrary = readLibrary,
       _deviceId = deviceId,
       _platformOf = platform,
       _now = now;

  final Future<List<PhotoBackupDevice>> Function() _listDevices;
  final Future<void> Function(
    String id,
    String platform,
    DeviceLibrary? library,
  )
  _reportLibrary;
  final Future<void> Function(String id) _forgetDevice;
  final Future<DeviceLibrary?> Function({bool prompt}) _readLibrary;
  final Future<String> Function() _deviceId;
  final String Function() _platformOf;
  final DateTime Function() _now;

  static String _platform() => BackupDeviceIdentity.platform;

  List<BackupDeviceItem> _devices = const [];
  bool _isLoading = false;
  Object? _error;
  String _errorAction = '';
  String? _forgettingId;

  /// The devices, this one first, each with its status.
  List<BackupDeviceItem> get devices => _devices;

  /// Whether a load is in flight.
  bool get isLoading => _isLoading;

  /// Why the last load or removal failed, or null. The page words it with
  /// [errorAction].
  Object? get error => _error;

  /// What failed, as a verb phrase for `Errors.message`.
  String get errorAction => _errorAction;

  /// The id of the device being removed, or null.
  String? get forgettingId => _forgettingId;

  /// Reports this device's library where it can be read, then lists the
  /// account's devices.
  Future<void> load() async {
    _isLoading = true;
    notifyListeners();
    try {
      final id = await _deviceId();
      final platform = _platformOf();
      final library = await _quietly(() => _readLibrary(prompt: true));
      if (library != null) {
        await _quietly(() => _reportLibrary(id, platform, library));
      }
      var listed = await _listDevices();
      if (library == null &&
          listed.any((d) => d.id == id && d.library != null)) {
        await _quietly(() => _reportLibrary(id, platform, null));
        listed = await _listDevices();
      }
      final now = _now();
      _devices = [
        for (final mine in [true, false])
          for (final device in listed)
            if ((device.id == id) == mine)
              BackupDeviceItem(
                id: device.id,
                name: photoBackupDeviceName(device.platform),
                status: photoBackupStatus(device, now),
                isThisDevice: mine,
                photoCount: device.photoCount,
                lastCopiedAt: device.lastUploadAt?.toLocal(),
                // A capture date carries no zone: show the day it spells.
                newestPhotoAt: device.newestTakenAt?.toUtc(),
                libraryCount: device.library?.count,
                libraryCheckedAt: device.library?.checkedAt?.toLocal(),
              ),
      ];
      _error = null;
    } catch (e) {
      _error = e;
      _errorAction = 'check your photo backup';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Removes the device [id] from the list, for a phone that was replaced.
  /// Its photos stay on the Quark.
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

  /// Runs [call], treating a failure as no answer.
  Future<T?> _quietly<T>(Future<T?> Function() call) async {
    try {
      return await call();
    } catch (e) {
      debugPrint('[photo_backup_controller.dart] $e');
      return null;
    }
  }
}
