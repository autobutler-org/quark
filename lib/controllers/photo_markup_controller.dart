import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/photo_retouch_controller.dart'
    show LoadPhotoPreviewFn;
import 'package:quark/services/files_service.dart';
import 'package:quark/services/photo_preview_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/photo_edit_formats.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Decodes encoded image bytes into an image to draw.
typedef DecodePhotoImageFn = Future<ui.Image> Function(Uint8List bytes);

typedef SavePhotoMarkupFn =
    Future<String> Function(
      String relPath,
      List<Map<String, Object?>> marks, {
      String? serial,
      bool asCopy,
    });

/// State behind the markup editor (#4196): the photo's preview, the marks
/// drawn on it with their undo history, the tool, color and width of the
/// next one, and the save.
///
/// Every mark drawn and every mark erased is a step in the history, so undo
/// and redo walk them one at a time. Marks are in fractions of the photo, so
/// the Quark draws them in the same place on the full photo when it renders
/// the save. The preview is the screen-sized upright one the viewer shows
/// first; the canvas draws the marks over it, so nothing is rendered here.
class PhotoMarkupController extends ChangeNotifier with SafeNotifier {
  PhotoMarkupController({
    required this.relPath,
    this.serial,
    this.loadPreview = PhotoPreviewService.downloadPreviewBytes,
    this.decode = decodePhotoImage,
    this.saveMarkup = FilesService.savePhotoMarkup,
  });

  /// The photo's path on its drive.
  final String relPath;

  /// The drive's serial, null for the internal one.
  final String? serial;

  final LoadPhotoPreviewFn loadPreview;
  final DecodePhotoImageFn decode;
  final SavePhotoMarkupFn saveMarkup;

  ui.Image? _preview;
  Object? _loadError;
  final List<List<PhotoMarkupMark>> _history = [const []];
  int _step = 0;
  PhotoMarkupTool _tool = PhotoMarkupTool.pen;
  ui.Color _color = PhotoMarkupMark.palette.first;
  double _width = PhotoMarkupMark.defaultWidth;
  bool _isSaving = false;

  /// The photo, null until it loads.
  ui.Image? get preview => _preview;

  /// What loading the preview failed with, null when it did not.
  Object? get loadError => _loadError;

  /// The marks as they stand, in order.
  List<PhotoMarkupMark> get marks => _history[_step];

  /// What a drag on the photo does.
  PhotoMarkupTool get tool => _tool;

  /// The next mark's color.
  ui.Color get color => _color;

  /// The next mark's width, as a fraction of the photo's long side.
  double get width => _width;

  /// Whether a save is running.
  bool get isSaving => _isSaving;

  /// Whether there is a step to undo.
  bool get canUndo => _step > 0;

  /// Whether there is an undone step to put back.
  bool get canRedo => _step < _history.length - 1;

  /// Whether the edit changes the photo, which is when there is anything to
  /// save or to discard.
  bool get hasChanges => marks.isNotEmpty;

  /// Whether the edit can be saved over the photo, rather than only as a
  /// copy.
  bool get canSaveOver => PhotoEditFormats.canSaveOver(relPath);

  /// Fetches and decodes the preview.
  Future<void> load() async {
    if (!PhotoEditFormats.canEdit(relPath)) {
      _loadError = const MessageException(Errors.photoEditUnsupportedFormat);
      notifyListeners();
      return;
    }
    try {
      final bytes = await loadPreview(relPath, serial: serial);
      if (bytes == null) throw Exception('The preview came back empty');
      final image = await decode(bytes);
      if (isDisposed) {
        image.dispose();
        return;
      }
      _preview = image;
      _loadError = null;
    } catch (e) {
      if (isDisposed) return;
      _loadError = e;
    }
    notifyListeners();
  }

  /// Adds a mark of the current tool, color and width along [points], in
  /// fractions of the photo. Past [PhotoMarkupMark.maxMarks] it adds
  /// nothing.
  void addMark(List<ui.Offset> points) {
    if (!_tool.draws || marks.length >= PhotoMarkupMark.maxMarks) return;
    _push([
      ...marks,
      PhotoMarkupMark(
        tool: _tool,
        points: points,
        color: _color,
        width: _width,
      ),
    ]);
  }

  /// Erases the mark at [index], as a step of its own.
  void erase(int index) {
    if (index < 0 || index >= marks.length) return;
    _push([...marks]..removeAt(index));
  }

  /// Takes back the last step.
  void undo() {
    if (!canUndo) return;
    _step--;
    notifyListeners();
  }

  /// Puts back the step last undone.
  void redo() {
    if (!canRedo) return;
    _step++;
    notifyListeners();
  }

  /// Sets what a drag on the photo does.
  void setTool(PhotoMarkupTool tool) {
    _tool = tool;
    notifyListeners();
  }

  /// Sets the next mark's color.
  void setColor(ui.Color color) {
    _color = color;
    notifyListeners();
  }

  /// Sets the next mark's width.
  void setWidth(double width) {
    _width = width;
    notifyListeners();
  }

  void _push(List<PhotoMarkupMark> next) {
    _history
      ..removeRange(_step + 1, _history.length)
      ..add(List.unmodifiable(next));
    _step++;
    notifyListeners();
  }

  /// Saves the edit, over the photo or [asCopy], and returns the path of
  /// the file that holds it. A failure is rethrown for the page to word.
  Future<String> save({required bool asCopy}) async {
    _isSaving = true;
    notifyListeners();
    try {
      return await saveMarkup(
        relPath,
        [for (final m in marks) m.toJson()],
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
    _preview?.dispose();
    super.dispose();
  }
}

/// Decodes [bytes] into an image.
Future<ui.Image> decodePhotoImage(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}
