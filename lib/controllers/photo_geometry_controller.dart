import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/photo_preview_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef LoadPhotoPreviewFn =
    Future<Uint8List?> Function(String relPath, {String? serial});
typedef DecodePhotoFn = Future<ui.Image> Function(Uint8List bytes);
typedef SavePhotoGeometryFn =
    Future<String> Function(
      String relPath,
      Map<String, Object?> geometry, {
      String? serial,
      bool asCopy,
    });

/// State behind the photo geometry editor (#4206): the photo's preview to
/// draw, the edit, the tool showing, and the save.
///
/// The preview is the screen-sized one the viewer shows first, upright, so
/// the corners a person places are where the Quark finds them in the full
/// photo: the edit is in fractions of the photo, whatever its size. The
/// Quark renders the save from the original.
class PhotoGeometryController extends ChangeNotifier with SafeNotifier {
  PhotoGeometryController({
    required this.relPath,
    this.serial,
    this.loadPreview = PhotoPreviewService.downloadPreviewBytes,
    this.decode = _decode,
    this.saveGeometry = FilesService.savePhotoGeometry,
  });

  /// The photo's path on its drive.
  final String relPath;

  /// The drive's serial, null for the internal one.
  final String? serial;

  final LoadPhotoPreviewFn loadPreview;
  final DecodePhotoFn decode;
  final SavePhotoGeometryFn saveGeometry;

  /// The extensions of the formats the Quark can save an edit over: the
  /// ones it encodes, JPEG and PNG. Any other photo is saved as a copy.
  static const _savesOver = {'jpg', 'jpeg', 'jpe', 'jfif', 'png'};

  ui.Image? _image;
  Object? _loadError;
  PhotoGeometry _geometry = const PhotoGeometry();
  PhotoGeometryTool _tool = PhotoGeometryTool.perspective;
  bool _isSaving = false;

  /// The decoded preview, null until it loads.
  ui.Image? get image => _image;

  /// What loading the preview failed with, null when it did not.
  Object? get loadError => _loadError;

  /// The edit as it stands.
  PhotoGeometry get geometry => _geometry;

  /// The tool showing.
  PhotoGeometryTool get tool => _tool;

  /// Whether a save is running.
  bool get isSaving => _isSaving;

  /// Whether the edit changes the photo, which is when there is anything
  /// to save or to discard.
  bool get hasChanges => !_geometry.isIdentity;

  /// Whether the edit can be saved over the photo, rather than only as a
  /// copy.
  bool get canSaveOver {
    final dot = relPath.lastIndexOf('.');
    return dot >= 0 &&
        _savesOver.contains(relPath.substring(dot + 1).toLowerCase());
  }

  /// Fetches and decodes the preview.
  Future<void> load() async {
    try {
      final bytes = await loadPreview(relPath, serial: serial);
      if (bytes == null) throw Exception('The preview came back empty');
      final image = await decode(bytes);
      if (isDisposed) {
        image.dispose();
        return;
      }
      _image = image;
      _loadError = null;
    } catch (e) {
      if (isDisposed) return;
      _loadError = e;
    }
    notifyListeners();
  }

  /// Replaces the edit.
  void setGeometry(PhotoGeometry geometry) {
    if (geometry == _geometry) return;
    _geometry = geometry;
    notifyListeners();
  }

  /// Places the four corners.
  void setCorners(List<ui.Offset> corners) =>
      setGeometry(_geometry.copyWith(corners: corners));

  /// Shows [tool].
  void setTool(PhotoGeometryTool tool) {
    if (tool == _tool) return;
    _tool = tool;
    notifyListeners();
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
