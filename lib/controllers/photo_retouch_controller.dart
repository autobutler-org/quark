import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/photo_preview_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef LoadPhotoPreviewFn =
    Future<Uint8List?> Function(String relPath, {String? serial});

/// Decodes encoded image bytes into the photo and its RGBA pixels.
typedef DecodePhotoPixelsFn = Future<PhotoPixels> Function(Uint8List bytes);

/// Applies retouch regions to RGBA pixels.
typedef RenderRetouchFn =
    Future<Uint8List> Function(
      PhotoPixels photo,
      List<PhotoRetouchRegion> regions,
    );

/// Turns RGBA pixels back into an image to draw.
typedef PixelsToImageFn =
    Future<ui.Image> Function(Uint8List rgba, int width, int height);

/// Finds where a heal along [points] with [brush] copies from, on [photo]
/// as [before] leaves it, or null when no patch fits.
typedef FindHealOffsetFn =
    Future<ui.Offset?> Function(
      PhotoPixels photo,
      List<PhotoRetouchRegion> before,
      List<ui.Offset> points,
      PhotoRetouchBrush brush,
    );

typedef SavePhotoRetouchFn =
    Future<String> Function(
      String relPath,
      List<Map<String, Object?>> regions, {
      String? serial,
      bool asCopy,
    });

/// A decoded photo: the image and its pixels as straight RGBA bytes.
@immutable
class PhotoPixels {
  const PhotoPixels({
    required this.image,
    required this.rgba,
    required this.width,
    required this.height,
  });

  final ui.Image image;
  final Uint8List rgba;
  final int width;
  final int height;
}

/// State behind the retouch editor (#4207, #4512, #4513, #4514): the photo's
/// preview, the regions drawn and clone and heal strokes painted on it with
/// their undo history, which one is selected, the settings for the next one,
/// the place a clone copies from, and the save.
///
/// Every region or stroke added, every removal and every source moved is a
/// step in the history, so undo and redo walk them one at a time. A clone
/// stroke copies from the picked source: its offset is the source less the
/// stroke's first point, so every stroke starts copying at the source. A heal
/// stroke finds its own, by patch matching on the preview as the steps
/// before it leave it ([findHealOffset]); the offset it finds travels in the
/// save, so the Quark never searches. The preview is the screen-sized upright
/// one the viewer shows first; regions are in fractions of the photo, so
/// the Quark finds them in the same place on the full photo, and it renders
/// the save with the same math the preview is drawn with
/// (`PhotoRetouchRenderer`).
class PhotoRetouchController extends ChangeNotifier with SafeNotifier {
  PhotoRetouchController({
    required this.relPath,
    this.serial,
    this.loadPreview = PhotoPreviewService.downloadPreviewBytes,
    this.decode = decodePhotoPixels,
    this.render = renderRetouchInBackground,
    this.toImage = pixelsToImage,
    this.findHealOffset = findHealOffsetInBackground,
    this.saveRetouch = FilesService.savePhotoRetouch,
  });

  /// The photo's path on its drive.
  final String relPath;

  /// The drive's serial, null for the internal one.
  final String? serial;

  final LoadPhotoPreviewFn loadPreview;
  final DecodePhotoPixelsFn decode;
  final RenderRetouchFn render;
  final PixelsToImageFn toImage;
  final FindHealOffsetFn findHealOffset;
  final SavePhotoRetouchFn saveRetouch;

  /// The extensions of the formats the Quark can decode to edit
  /// (`photoutil.DecodeImage` in Go). Camera RAW, HEIC, AVIF and JPEG XL
  /// cannot be edited on the Quark (#4207).
  static const _editable = {
    '.jpg',
    '.jpeg',
    '.jpe',
    '.jfif',
    '.png',
    '.gif',
    '.webp',
    '.bmp',
    '.tif',
    '.tiff',
  };

  /// The extensions of the formats the Quark can save an edit over: the
  /// ones it encodes, JPEG and PNG. Any other photo is saved as a copy.
  static const _savesOver = {'.jpg', '.jpeg', '.jpe', '.jfif', '.png'};

  PhotoPixels? _photo;
  ui.Image? _rendered;
  Object? _loadError;
  final List<List<PhotoRetouchRegion>> _history = [const []];
  int _step = 0;
  int? _selected;
  PhotoRetouchEffect _effect = PhotoRetouchEffect.blur;
  PhotoRetouchShape _shape = PhotoRetouchShape.rectangle;
  double _strength = 0;
  PhotoRetouchBrush _brush = const PhotoRetouchBrush();
  ui.Offset? _source;
  bool _pickingSource = false;
  bool _isSaving = false;
  int _renders = 0;
  int _historyGeneration = 0;

  /// The preview as retouched, null until the photo loads.
  ui.Image? get preview => _rendered ?? _photo?.image;

  /// What loading the preview failed with, null when it did not.
  Object? get loadError => _loadError;

  /// The regions as they stand, in order.
  List<PhotoRetouchRegion> get regions => _history[_step];

  /// The index in [regions] of the selected one, or null.
  int? get selected => _selected;

  /// What the next region does.
  PhotoRetouchEffect get effect => _effect;

  /// The shape a drag draws: the one [effect] locks it to, if any, or the
  /// one last picked. Picking red eye and then blur again gives back the
  /// shape picked before.
  PhotoRetouchShape get shape => _effect.lockedShape ?? _shape;

  /// The next region's strength, 0 to 1.
  double get strength => _strength;

  /// The brush the next clone stroke paints with.
  PhotoRetouchBrush get brush => _brush;

  /// Where a clone copies from, in fractions of the photo, or null until
  /// one is picked.
  ui.Offset? get source => _source;

  /// Whether the next tap on the photo picks the [source]: when clone is the
  /// effect and there is none yet, or after [pickSource].
  bool get isPickingSource =>
      _effect.picksSource && (_pickingSource || _source == null);

  /// Whether a save is running.
  bool get isSaving => _isSaving;

  /// Whether there is a step to undo.
  bool get canUndo => _step > 0;

  /// Whether there is an undone step to put back.
  bool get canRedo => _step < _history.length - 1;

  /// Whether the edit changes the photo, which is when there is anything
  /// to save or to discard.
  bool get hasChanges => regions.isNotEmpty;

  /// Whether the Quark can decode and edit the photo at [relPath].
  bool get canEdit => _editable.contains(fileExtension(relPath));

  /// Whether the edit can be saved over the photo, rather than only as a
  /// copy.
  bool get canSaveOver => _savesOver.contains(fileExtension(relPath));

  /// Fetches and decodes the preview.
  Future<void> load() async {
    if (!canEdit) {
      _loadError = const MessageException(Errors.photoEditUnsupportedFormat);
      notifyListeners();
      return;
    }
    try {
      final bytes = await loadPreview(relPath, serial: serial);
      if (bytes == null) throw Exception('The preview came back empty');
      final photo = await decode(bytes);
      if (isDisposed) {
        photo.image.dispose();
        return;
      }
      _photo = photo;
      _loadError = null;
    } catch (e) {
      if (isDisposed) return;
      _loadError = e;
    }
    notifyListeners();
  }

  /// Adds a region of the current effect, shape and strength, outlined by
  /// [points] in fractions of the photo, or for clone a stroke along them
  /// with the current brush, copying from the [source]. A clone stroke with
  /// no source picked adds nothing. A heal stroke is added once
  /// [findHealOffset] finds its patch, and not at all when none fits.
  void addRegion(List<ui.Offset> points) {
    if (regions.length >= PhotoRetouchRegion.maxRegions) return;
    if (_effect == PhotoRetouchEffect.heal) {
      unawaited(_addHeal(points));
      return;
    }
    final source = _source;
    final clone = _effect.hasBrush;
    if (clone && source == null) return;
    _push([
      ...regions,
      PhotoRetouchRegion(
        effect: _effect,
        shape: shape,
        points: points,
        strength: clone ? 0 : _strength,
        brush: clone ? _brush : null,
        offset: clone ? source! - points.first : null,
      ),
    ]);
  }

  Future<void> _addHeal(List<ui.Offset> points) async {
    final photo = _photo;
    if (photo == null) return;
    final brush = _brush;
    final gen = _historyGeneration;
    final offset = await findHealOffset(photo, regions, points, brush);
    if (isDisposed ||
        gen != _historyGeneration ||
        offset == null ||
        regions.length >= PhotoRetouchRegion.maxRegions) {
      return;
    }
    _push([
      ...regions,
      PhotoRetouchRegion(
        effect: PhotoRetouchEffect.heal,
        shape: PhotoRetouchShape.stroke,
        points: points,
        brush: brush,
        offset: offset,
      ),
    ]);
  }

  /// Moves where the selected clone or heal stroke copies from to
  /// [offset], in fractions of the photo, as a step of its own. The stroke
  /// stays selected.
  void moveSelectedSource(ui.Offset offset) {
    final index = _selected;
    if (index == null || regions[index].offset == null) return;
    _push([...regions]..[index] = regions[index].withOffset(offset), index);
  }

  /// Makes the next tap on the photo pick the place a clone copies from.
  void pickSource() {
    _pickingSource = true;
    notifyListeners();
  }

  /// Sets the place a clone copies from, in fractions of the photo.
  void setSource(ui.Offset source) {
    _source = source;
    _pickingSource = false;
    notifyListeners();
  }

  /// Sets the brush the next clone stroke paints with.
  void setBrush(PhotoRetouchBrush brush) {
    _brush = brush;
    notifyListeners();
  }

  /// Selects the region at [index], or none.
  void select(int? index) {
    if (index == _selected) return;
    _selected = index;
    notifyListeners();
  }

  /// Removes the selected region, as a step of its own.
  void removeSelected() {
    final index = _selected;
    if (index == null) return;
    _push([...regions]..removeAt(index));
  }

  /// Takes back the last step.
  void undo() {
    if (!canUndo) return;
    _step--;
    _changed();
  }

  /// Puts back the step last undone.
  void redo() {
    if (!canRedo) return;
    _step++;
    _changed();
  }

  /// Sets the next region's effect.
  void setEffect(PhotoRetouchEffect effect) {
    _effect = effect;
    notifyListeners();
  }

  /// Sets the shape a drag draws.
  void setShape(PhotoRetouchShape shape) {
    _shape = shape;
    notifyListeners();
  }

  /// Sets the next region's strength.
  void setStrength(double strength) {
    _strength = strength;
    notifyListeners();
  }

  /// Makes [next] a step, with the region at [select] selected after it.
  void _push(List<PhotoRetouchRegion> next, [int? select]) {
    _history
      ..removeRange(_step + 1, _history.length)
      ..add(List.unmodifiable(next));
    _step++;
    _changed(select);
  }

  void _changed([int? select]) {
    _historyGeneration++;
    _selected = select;
    notifyListeners();
    unawaited(_render());
  }

  /// Draws the preview with the regions as they stand. A render that a
  /// later one overtook is dropped.
  Future<void> _render() async {
    final photo = _photo;
    if (photo == null) return;
    final ticket = ++_renders;
    final shown = regions;
    ui.Image? image;
    if (shown.isNotEmpty) {
      final rgba = await render(photo, shown);
      if (isDisposed || ticket != _renders) return;
      image = await toImage(rgba, photo.width, photo.height);
    }
    if (isDisposed || ticket != _renders) {
      image?.dispose();
      return;
    }
    _rendered?.dispose();
    _rendered = image;
    notifyListeners();
  }

  /// Saves the edit, over the photo or [asCopy], and returns the path of
  /// the file that holds it. A failure is rethrown for the page to word.
  Future<String> save({required bool asCopy}) async {
    _isSaving = true;
    notifyListeners();
    try {
      return await saveRetouch(
        relPath,
        [for (final r in regions) r.toJson()],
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
    _rendered?.dispose();
    _photo?.image.dispose();
    super.dispose();
  }
}

/// Decodes [bytes] into an image and its straight RGBA pixels.
Future<PhotoPixels> decodePhotoPixels(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final ui.Image image;
  try {
    image = (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
  final data = await image.toByteData();
  if (data == null) {
    image.dispose();
    throw Exception('The preview has no pixels');
  }
  return PhotoPixels(
    image: image,
    rgba: data.buffer.asUint8List(),
    width: image.width,
    height: image.height,
  );
}

/// Applies [regions] to [photo]'s pixels off the UI thread where the
/// platform has one.
Future<Uint8List> renderRetouchInBackground(
  PhotoPixels photo,
  List<PhotoRetouchRegion> regions,
) => compute(_renderJob, (photo.rgba, photo.width, photo.height, regions));

Uint8List _renderJob((Uint8List, int, int, List<PhotoRetouchRegion>) job) =>
    PhotoRetouchRenderer.render(job.$1, job.$2, job.$3, job.$4);

/// Renders [before] on [photo]'s pixels and finds a heal's patch on them,
/// off the UI thread where the platform has one.
Future<ui.Offset?> findHealOffsetInBackground(
  PhotoPixels photo,
  List<PhotoRetouchRegion> before,
  List<ui.Offset> points,
  PhotoRetouchBrush brush,
) => compute(_findHealJob, (
  photo.rgba,
  photo.width,
  photo.height,
  before,
  points,
  brush,
));

ui.Offset? _findHealJob(
  (
    Uint8List,
    int,
    int,
    List<PhotoRetouchRegion>,
    List<ui.Offset>,
    PhotoRetouchBrush,
  )
  job,
) {
  final (rgba, w, h, before, points, brush) = job;
  final pixels = before.isEmpty
      ? rgba
      : PhotoRetouchRenderer.render(rgba, w, h, before);
  return PhotoRetouchRenderer.findHealOffset(pixels, w, h, points, brush);
}

/// Turns straight RGBA [rgba] into an image.
Future<ui.Image> pixelsToImage(Uint8List rgba, int width, int height) {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    rgba,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}
