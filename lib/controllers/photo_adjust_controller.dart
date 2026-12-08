import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/photo_adjust_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef PreviewPhotoAdjustmentsFn =
    Future<Uint8List> Function(
      String relPath,
      Map<String, double> adjustments, {
      String? serial,
      int maxSide,
    });
typedef SavePhotoAdjustmentsFn =
    Future<String> Function(
      String relPath,
      Map<String, double> adjustments, {
      String? serial,
      bool asCopy,
    });

/// State behind the light and color editor (#4204): the adjustments, the
/// preview the Quark drew for them, and the save.
///
/// The Quark draws every preview with the same formula it saves with, so
/// what the person sees is what Save writes. A preview is asked for once the
/// sliders rest for [debounce], and only one is in flight at a time: when it
/// comes back for adjustments that have moved on since, the next is asked
/// for straight away.
class PhotoAdjustController extends ChangeNotifier with SafeNotifier {
  PhotoAdjustController({
    required this.relPath,
    this.serial,
    this.loadPreview = FilesService.previewPhotoAdjustments,
    this.saveAdjustments = FilesService.savePhotoAdjustments,
    this.debounce = PhotoAdjustConfig.previewDebounce,
  });

  /// The photo's path on its drive.
  final String relPath;

  /// The drive's serial, null for the internal one.
  final String? serial;

  final PreviewPhotoAdjustmentsFn loadPreview;
  final SavePhotoAdjustmentsFn saveAdjustments;

  /// How long the sliders rest before a preview is asked for.
  final Duration debounce;

  /// The extensions of the formats the Quark can save an edit over: the
  /// ones it encodes, JPEG and PNG. Any other photo is saved as a copy.
  static const _savesOver = {'jpg', 'jpeg', 'jpe', 'jfif', 'png'};

  PhotoAdjustments _adjustments = const PhotoAdjustments();
  Uint8List? _preview;
  PhotoAdjustments? _previewOf;
  Object? _previewError;
  bool _isPreviewing = false;
  bool _isSaving = false;
  Timer? _timer;

  /// The adjustments as they stand.
  PhotoAdjustments get adjustments => _adjustments;

  /// The latest preview, a JPEG, or null until the first one arrives.
  Uint8List? get preview => _preview;

  /// What the latest preview request failed with, null when it did not.
  Object? get previewError => _previewError;

  /// Whether a preview is being drawn.
  bool get isPreviewing => _isPreviewing;

  /// Whether a save is running.
  bool get isSaving => _isSaving;

  /// Whether any adjustment is set, which is when there is anything to save
  /// or to discard.
  bool get hasChanges => !_adjustments.isIdentity;

  /// Whether the edit can be saved over the photo, rather than only as a
  /// copy.
  bool get canSaveOver {
    final dot = relPath.lastIndexOf('.');
    return dot >= 0 &&
        _savesOver.contains(relPath.substring(dot + 1).toLowerCase());
  }

  /// Asks for the first preview: the photo as it is.
  Future<void> load() => _refreshPreview();

  /// Replaces the adjustments, and asks for their preview once the sliders
  /// rest.
  void setAdjustments(PhotoAdjustments adjustments) {
    if (adjustments == _adjustments) return;
    _adjustments = adjustments;
    notifyListeners();
    _timer?.cancel();
    _timer = Timer(debounce, _refreshPreview);
  }

  /// Draws previews until one matches the adjustments as they stand. A call
  /// while one is in flight leaves it to that one.
  Future<void> _refreshPreview() async {
    if (_isPreviewing || isDisposed) return;
    if (_preview != null && _previewOf == _adjustments) return;
    _isPreviewing = true;
    notifyListeners();
    try {
      while (true) {
        final wanted = _adjustments;
        try {
          final bytes = await loadPreview(
            relPath,
            wanted.toJson(),
            serial: serial,
            maxSide: PhotoAdjustConfig.previewMaxSide,
          );
          if (isDisposed) return;
          _preview = bytes;
          _previewOf = wanted;
          _previewError = null;
        } catch (e) {
          if (isDisposed) return;
          _previewError = e;
          return;
        }
        if (wanted == _adjustments) return;
        notifyListeners();
      }
    } finally {
      _isPreviewing = false;
      notifyListeners();
    }
  }

  /// Saves the edit, over the photo or [asCopy], and returns the path of
  /// the file that holds it. A failure is rethrown for the page to word.
  Future<String> save({required bool asCopy}) async {
    _isSaving = true;
    notifyListeners();
    try {
      return await saveAdjustments(
        relPath,
        _adjustments.toJson(),
        serial: serial,
        asCopy: asCopy,
      );
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
