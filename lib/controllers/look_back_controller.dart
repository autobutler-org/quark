import 'package:flutter/foundation.dart';
import 'package:quark/controllers/photos_controller.dart' show LoadedPhoto;
import 'package:quark/models/look_back.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Holds the look-back in Photos (#3497): the account's photos from this
/// calendar day and this week in earlier years, whether the account shows it
/// at all, and the dismissal of one photo.
///
/// The Quark picks the photos by date alone and leaves out what the account
/// cannot read, its archived and private photos, and what it dismissed; this
/// only groups them by year for `LookBackStrip`. Photos uses [load]; Settings
/// uses [loadSetting] and [setEnabled].
class LookBackController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller. A test passes fakes for the service calls.
  LookBackController({
    Future<LookBackResponse> Function() getLookBack = FilesService.getLookBack,
    Future<void> Function({required String relPath, String serial})
        dismissPhoto =
        FilesService.dismissLookBackPhoto,
    Future<bool> Function() getEnabled = SettingsService.getMyLookBackEnabled,
    Future<void> Function(bool) saveEnabled =
        SettingsService.setMyLookBackEnabled,
    Future<Uint8List?> Function(String filePath, {String? serial})?
    downloadFileBytes,
    Uri Function(String filePath, {String? serial})? thumbnailUrl,
  }) : _getLookBack = getLookBack,
       _dismissPhoto = dismissPhoto,
       _getEnabled = getEnabled,
       _saveEnabled = saveEnabled,
       _downloadFileBytes =
           downloadFileBytes ??
           ((path, {serial}) =>
               FilesService.downloadFileBytes(path, serial: serial)),
       _thumbnailUrl =
           thumbnailUrl ??
           ((path, {serial}) =>
               FilesService.constructThumbnailUrl(path, serial: serial));

  final Future<LookBackResponse> Function() _getLookBack;
  final Future<void> Function({required String relPath, String serial})
  _dismissPhoto;
  final Future<bool> Function() _getEnabled;
  final Future<void> Function(bool) _saveEnabled;
  final Future<Uint8List?> Function(String filePath, {String? serial})
  _downloadFileBytes;
  final Uri Function(String filePath, {String? serial}) _thumbnailUrl;

  List<LookBackPhoto> _photos = const [];
  bool _enabled = true;
  bool _hasLoadedSetting = false;
  bool _isSaving = false;
  String? _error;

  /// The look-back's photos, the most recent year first. Empty until [load]
  /// answers, and while the look-back is off.
  List<LookBackPhoto> get photos => _photos;

  /// Whether the account shows the look-back: on until the Quark says
  /// otherwise.
  bool get enabled => _enabled;

  /// Whether [loadSetting] has read the account's choice, so Settings can
  /// keep its switch off until it knows.
  bool get hasLoadedSetting => _hasLoadedSetting;

  /// Whether [setEnabled] is saving.
  bool get isSaving => _isSaving;

  /// The last failure, worded for the user, or null.
  String? get error => _error;

  /// Whether Photos has anything to show: on, and with photos.
  bool get isVisible => _enabled && _photos.isNotEmpty;

  /// [photos] grouped by year for `LookBackStrip`, in the same order.
  List<LookBackYear> get years {
    final years = <LookBackYear>[];
    for (final photo in _photos) {
      final item = PhotoItem(id: photo.id, name: photo.photo.fileName);
      if (years.isNotEmpty && years.last.yearsAgo == photo.yearsAgo) {
        years.last.photos.add(item);
      } else {
        years.add(LookBackYear(yearsAgo: photo.yearsAgo, photos: [item]));
      }
    }
    return years;
  }

  /// Where [photos]' position of [id] is, -1 when it is not there.
  int indexOf(String id) => _photos.indexWhere((p) => p.id == id);

  /// The thumbnail URL of the photo [id], or null when it is gone.
  Uri? thumbnailUrl(String id) {
    final index = indexOf(id);
    if (index < 0) return null;
    final photo = _photos[index].photo;
    return _thumbnailUrl(photo.relPath, serial: photo.serial);
  }

  /// Fetches the look-back. A failure keeps what was shown and sets [error];
  /// Photos shows the strip only when there is something to show, so a
  /// failure never takes the page down.
  Future<void> load() async {
    try {
      final response = await _getLookBack();
      _enabled = response.enabled;
      _photos = response.enabled ? response.photos : const [];
      _error = null;
    } catch (e) {
      _error = Errors.message(e, 'load your look-back');
    }
    notifyListeners();
  }

  /// Keeps the photo [id] out of the look-back from now on. It leaves the
  /// strip at once; a failed save puts it back and rethrows, for the page
  /// to say so.
  Future<void> dismiss(String id) async {
    final index = indexOf(id);
    if (index < 0) return;
    final photo = _photos[index];
    _photos = [..._photos]..removeAt(index);
    notifyListeners();
    try {
      await _dismissPhoto(
        relPath: photo.photo.relPath,
        serial: photo.photo.serial,
      );
    } catch (_) {
      _photos = [..._photos]..insert(index.clamp(0, _photos.length), photo);
      notifyListeners();
      rethrow;
    }
  }

  /// Reads whether the account shows the look-back, for Settings.
  Future<void> loadSetting() async {
    try {
      _enabled = await _getEnabled();
      _hasLoadedSetting = true;
      _error = null;
    } catch (e) {
      _error = Errors.message(e, 'load your settings');
    }
    notifyListeners();
  }

  /// Turns the look-back on or off for the account. A failed save puts the
  /// switch back and sets [error].
  Future<void> setEnabled(bool enabled) async {
    final before = _enabled;
    _enabled = enabled;
    _isSaving = true;
    notifyListeners();
    try {
      await _saveEnabled(enabled);
      _error = null;
      if (!enabled) _photos = const [];
    } catch (e) {
      _enabled = before;
      _error = Errors.message(e, 'save your settings');
    }
    _isSaving = false;
    notifyListeners();
  }

  /// Loads the photo at [index] of [photos] for the image viewer.
  Future<LoadedPhoto> loadPhotoAt(int index) async {
    if (index < 0 || index >= _photos.length) return (null, '', null, null);
    final photo = _photos[index].photo;
    final bytes = await _downloadFileBytes(photo.relPath, serial: photo.serial);
    return (bytes, photo.fileName, photo.relPath, photo.serial);
  }
}
