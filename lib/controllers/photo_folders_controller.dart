import 'package:flutter/foundation.dart';
import 'package:quark/controllers/file_browser_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/quark_widget_items.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/upload_destination.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Holds the Settings section that chooses which folders feed Photos
/// (#4172): the account's [PhotoFolders], the drives a folder can be on, and
/// the save of each change.
///
/// Every change is saved to the account at once, and the Quark's answer
/// replaces what is shown. A failed save puts back what was there and sets
/// [error].
class PhotoFoldersController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller. A test passes fakes for the service calls.
  PhotoFoldersController({
    Future<PhotoFolders> Function() load = SettingsService.getMyPhotoFolders,
    Future<PhotoFolders> Function(PhotoFolders) save =
        SettingsService.setMyPhotoFolders,
    Future<List<StorageDevice>> Function() listDevices = listDevicesFresh,
    Future<List<FileNode>> Function(String path, String serial)? listFiles,
  }) : _load = load,
       _save = save,
       _listDevices = listDevices,
       _listFiles = listFiles ?? _filesOn;

  final Future<PhotoFolders> Function() _load;
  final Future<PhotoFolders> Function(PhotoFolders) _save;
  final Future<List<StorageDevice>> Function() _listDevices;
  final Future<List<FileNode>> Function(String path, String serial) _listFiles;

  PhotoFolders _folders = const PhotoFolders();
  List<UploadTarget> _drives = const [];
  bool _isLoading = true;
  bool _isSaving = false;
  String? _error;
  String _addSerial = '';

  /// The account's photo folders as last loaded or saved.
  PhotoFolders get folders => _folders;

  /// The drives a folder can be chosen on. Empty until [load] lists them, or
  /// when listing them failed, in which case only the internal drive is
  /// offered.
  List<UploadTarget> get drives => _drives;

  /// Whether the setting is still being read.
  bool get isLoading => _isLoading;

  /// Whether a change is being saved.
  bool get isSaving => _isSaving;

  /// The drive the next folder is chosen on, `''` for the internal one.
  String get addSerial => _addSerial;

  /// Chooses the drive the next folder is chosen on.
  void selectAddDrive(String serial) {
    _addSerial = serial;
    notifyListeners();
  }

  /// The last load or save that failed, worded for the user, or null.
  String? get error => _error;

  /// The name of the drive [serial], for a rule's subtitle: its listed name,
  /// "Internal storage" for the internal drive, and the serial itself for a
  /// drive that is not connected.
  String driveName(String serial) {
    final drive = _drives.where((d) => d.serial == serial).firstOrNull;
    if (drive != null && drive.name.isNotEmpty) return drive.name;
    return serial.isEmpty ? 'Internal storage' : serial;
  }

  /// Lists [path] on the drive [serial], for the folder picker.
  Future<List<FileNode>> listFolder(String path, String serial) =>
      _listFiles(path, serial);

  /// Reads the account's setting and the drives.
  Future<void> load() async {
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      _folders = await _load();
    } catch (e) {
      _error = Errors.message(e, 'load your photo folders');
    }
    try {
      _drives = [
        for (final device in await _listDevices()) device.toUploadTarget(),
      ];
    } catch (e) {
      debugPrint('[photo_folders_controller.dart] listing drives: $e');
    }
    _isLoading = false;
    notifyListeners();
  }

  /// Chooses whether the listed folders are left out or are all that shows.
  Future<void> setMode(PhotoFolderMode mode) {
    if (mode == _folders.mode) return Future.value();
    return _change(_folders.copyWith(mode: mode));
  }

  /// Adds the folder [path] on the drive [serial]. A folder already listed
  /// is not added twice. [path] is written as the folder picker answers it,
  /// with a leading slash, or `/` for the whole drive.
  Future<void> addFolder(String serial, String path) {
    final rule = PhotoFolderRule(
      serial: serial,
      path: path.split('/').where((part) => part.isNotEmpty).join('/'),
    );
    if (_folders.folders.contains(rule)) return Future.value();
    return _change(_folders.copyWith(folders: [..._folders.folders, rule]));
  }

  /// Removes [rule].
  Future<void> removeFolder(PhotoFolderRule rule) => _change(
    _folders.copyWith(
      folders: [
        for (final r in _folders.folders)
          if (r != rule) r,
      ],
    ),
  );

  Future<void> _change(PhotoFolders next) async {
    final before = _folders;
    _folders = next;
    _isSaving = true;
    _error = null;
    notifyListeners();
    try {
      _folders = await _save(next);
    } catch (e) {
      _folders = before;
      _error = Errors.message(e, 'save your photo folders');
    }
    _isSaving = false;
    notifyListeners();
  }

  static Future<List<FileNode>> _filesOn(String path, String serial) =>
      const FileBrowserController().fetchDeviceFiles(path, serial);
}
