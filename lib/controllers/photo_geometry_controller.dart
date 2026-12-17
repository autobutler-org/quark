import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/photo_edit_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/photo_edit_formats.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef LoadPhotoMetadataFn =
    Future<PhotoMetadata> Function(String relPath, {String? serial});
typedef PreviewPhotoGeometryFn =
    Future<Uint8List> Function(
      String relPath,
      Map<String, Object?> geometry, {
      String? serial,
      int maxSide,
    });
typedef DecodePhotoFn = Future<ui.Image> Function(Uint8List bytes);
typedef SavePhotoGeometryFn =
    Future<String> Function(
      String relPath,
      Map<String, Object?> geometry, {
      String? serial,
      bool asCopy,
    });

/// State behind the perspective and lens editor (#4206): the edit, the tool
/// showing, the preview the Quark drew for them, and the save.
///
/// The Quark draws every preview with the same mapping it saves with, so
/// what the person sees is what Save writes. On the corners tool the preview
/// is the photo with only its lens corrections, the one the corners are
/// placed on; on the others it is the whole edit. A preview is asked for
/// once the edit rests for [debounce], and only one is in flight at a time:
/// when it comes back for an edit that has moved on since, the next is asked
/// for straight away.
class PhotoGeometryController extends ChangeNotifier with SafeNotifier {
  PhotoGeometryController({
    required this.relPath,
    this.serial,
    PhotoLensProfile? initialLensProfile,
    this.loadMetadata = FilesService.getPhotoMetadata,
    this.loadPreview = FilesService.previewPhotoGeometry,
    this.decode = _decode,
    this.saveGeometry = FilesService.savePhotoGeometry,
    this.debounce = PhotoEditConfig.previewDebounce,
  }) : _matchedLensProfile =
           initialLensProfile != null && !initialLensProfile.isIdentity
           ? initialLensProfile
           : null,
       _lensProfileResolved = initialLensProfile != null {
    if (_matchedLensProfile != null) {
      _geometry = PhotoGeometry(lensProfile: _matchedLensProfile);
    }
  }

  /// The photo's path on its drive.
  final String relPath;

  /// The drive's serial, null for the internal one.
  final String? serial;

  final LoadPhotoMetadataFn loadMetadata;
  final PreviewPhotoGeometryFn loadPreview;
  final DecodePhotoFn decode;
  final SavePhotoGeometryFn saveGeometry;

  /// How long the edit rests before a preview is asked for.
  final Duration debounce;

  PhotoGeometry _geometry = const PhotoGeometry();
  PhotoGeometryTool _tool = PhotoGeometryTool.perspective;
  PhotoLensProfile? _matchedLensProfile;
  bool _lensProfileResolved;
  ui.Image? _image;
  PhotoGeometry? _imageOf;
  Object? _previewError;
  bool _isPreviewing = false;
  bool _isSaving = false;
  Timer? _timer;

  /// The edit as it stands.
  PhotoGeometry get geometry => _geometry;

  /// The tool showing.
  PhotoGeometryTool get tool => _tool;

  /// The lensfun profile matched to this photo's EXIF, or null when none
  /// matched (#4510).
  PhotoLensProfile? get matchedLensProfile => _matchedLensProfile;

  /// The latest preview, decoded, or null until the first one arrives.
  ui.Image? get image => _image;

  /// What the latest preview request failed with, null when it did not.
  Object? get previewError => _previewError;

  /// Whether a preview is being drawn.
  bool get isPreviewing => _isPreviewing;

  /// Whether a save is running.
  bool get isSaving => _isSaving;

  /// Whether the corners can be placed: the corners tool is showing and the
  /// preview on screen is the photo they are placed on.
  bool get isPlacingCorners =>
      _tool == PhotoGeometryTool.corners &&
      _image != null &&
      _imageOf == _geometry.lensOnly;

  /// Whether the edit changes the photo, which is when there is anything
  /// to save or to discard.
  bool get hasChanges => !_geometry.isIdentity;

  /// Whether the edit can be saved over the photo, rather than only as a
  /// copy.
  bool get canSaveOver => PhotoEditFormats.canSaveOver(relPath);

  /// The edit the preview should show: only the lens corrections while the
  /// corners are placed, the whole edit otherwise.
  PhotoGeometry get _shown =>
      _tool == PhotoGeometryTool.corners ? _geometry.lensOnly : _geometry;

  /// Resolves any matched lensfun profile from metadata, enables automatic
  /// lens correction when one matches, and asks for the first preview.
  Future<void> load() async {
    if (!_lensProfileResolved) {
      _lensProfileResolved = true;
      try {
        final meta = await loadMetadata(relPath, serial: serial);
        if (isDisposed) return;
        final profile = meta.lensProfile;
        if (profile != null && !profile.isIdentity) {
          _matchedLensProfile = profile;
          if (_geometry == const PhotoGeometry()) {
            _geometry = PhotoGeometry(lensProfile: profile);
          }
          notifyListeners();
        }
      } catch (_) {
        // Metadata lookup is best-effort: without it, manual sliders still work.
      }
    }
    if (isDisposed) return;
    await _refreshPreview();
  }

  /// Replaces the edit, and asks for its preview once it rests.
  void setGeometry(PhotoGeometry geometry) {
    if (geometry == _geometry) return;
    _geometry = geometry;
    _schedulePreview();
  }

  /// Places the four corners.
  void setCorners(List<ui.Offset> corners) => setGeometry(
    _geometry.copyWith(vertical: 0, horizontal: 0, corners: corners),
  );

  /// Shows [tool], and asks for the preview it shows.
  void setTool(PhotoGeometryTool tool) {
    if (tool == _tool) return;
    _tool = tool;
    _schedulePreview();
  }

  void _schedulePreview() {
    notifyListeners();
    _timer?.cancel();
    _timer = Timer(debounce, _refreshPreview);
  }

  /// Draws previews until one matches the edit as it stands. A call while
  /// one is in flight leaves it to that one.
  Future<void> _refreshPreview() async {
    if (_isPreviewing || isDisposed) return;
    if (_image != null && _imageOf == _shown) {
      if (_previewError != null) {
        _previewError = null;
        notifyListeners();
      }
      return;
    }
    _isPreviewing = true;
    notifyListeners();
    try {
      while (true) {
        final wanted = _shown;
        try {
          final bytes = await loadPreview(
            relPath,
            wanted.toJson(),
            serial: serial,
            maxSide: PhotoEditConfig.previewMaxSide,
          );
          final image = await decode(bytes);
          if (isDisposed) {
            image.dispose();
            return;
          }
          _image?.dispose();
          _image = image;
          _imageOf = wanted;
          _previewError = null;
        } catch (e) {
          if (isDisposed) return;
          _previewError = _image != null && _imageOf == _shown ? null : e;
          return;
        }
        if (wanted == _shown) return;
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
      return await saveGeometry(
        relPath,
        _geometry.toJson(),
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
    _image?.dispose();
    super.dispose();
  }

  static Future<ui.Image> _decode(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }
}
