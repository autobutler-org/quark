import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/montage_previews.dart';
import 'package:quark/models/montage_photo.dart';
import 'package:quark/services/photo_montage_service.dart';
import 'package:quark/utils/montage_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Saves a collage through the Quark.
typedef CreateCollage =
    Future<MontageResult> Function({
      required List<Map<String, Object?>> tiles,
      required int width,
      required int height,
      required int border,
      required String borderColor,
    });

/// The collage editor's state (#4190): the layout, which photo is in which
/// tile and how it sits there, the collage's shape, and its border.
///
/// The preview is drawn from [previews]; [save] asks the Quark to render the
/// collage from the originals, as the preview shows it.
class CollageEditorController extends ChangeNotifier with SafeNotifier {
  /// Creates the editor for [photos], two to nine of them.
  CollageEditorController({
    required List<MontagePhoto> photos,
    LoadMontagePreview loadPreview = PhotoMontageService.loadPreview,
    CreateCollage createCollage = PhotoMontageService.createCollage,
  }) : previews = MontagePreviews(photos, loadPreview: loadPreview),
       _createCollage = createCollage {
    _layout = layouts.last;
    _order = [for (var i = 0; i < photos.length; i++) i];
    _crops = List.filled(_layout.tiles.length, CollageCrop.cover);
    previews.addListener(notifyListeners);
  }

  /// The photos' previews.
  final MontagePreviews previews;
  final CreateCollage _createCollage;

  late CollageLayout _layout;
  late List<int> _order;
  late List<CollageCrop> _crops;
  CollageAspect _aspect = CollageAspect.square;
  double _border = MontageConfig.defaultBorder;
  Color _borderColor = MontageConfig.borderColors.first.color;
  bool _isSaving = false;

  /// The layouts the photos can fill.
  List<CollageLayout> get layouts =>
      CollageLayout.forPhotos(previews.photos.length);

  /// The layout picked.
  CollageLayout get layout => _layout;

  /// The shape picked.
  CollageAspect get aspect => _aspect;

  /// The border width, as a fraction of the collage's short side.
  double get border => _border;

  /// The border color.
  Color get borderColor => _borderColor;

  /// Whether the Quark is rendering the collage.
  bool get isSaving => _isSaving;

  /// The photo index in tile [tile].
  int photoIn(int tile) => _order[tile];

  /// Each tile's photo's shape.
  List<double> get tileAspects => [
    for (var i = 0; i < _layout.tiles.length; i++) previews.aspect(_order[i]),
  ];

  /// How each tile's photo sits in it.
  List<CollageCrop> get crops => List.unmodifiable(_crops);

  /// Picks [layout]; every photo goes back to its smallest, centered.
  void setLayout(CollageLayout layout) {
    _layout = layout;
    _crops = List.filled(layout.tiles.length, CollageCrop.cover);
    notifyListeners();
  }

  /// Picks the collage's shape, which reshapes every tile.
  void setAspect(CollageAspect aspect) {
    _aspect = aspect;
    _crops = List.filled(_layout.tiles.length, CollageCrop.cover);
    notifyListeners();
  }

  /// Sets the border width.
  void setBorder(double border) {
    _border = border;
    notifyListeners();
  }

  /// Sets the border color.
  void setBorderColor(Color color) {
    _borderColor = color;
    notifyListeners();
  }

  /// Sets how tile [tile]'s photo sits in it.
  void setCrop(int tile, CollageCrop crop) {
    _crops[tile] = crop;
    notifyListeners();
  }

  /// Swaps the photos in tiles [from] and [to], each centered in its new
  /// tile.
  void swap(int from, int to) {
    final photo = _order[from];
    _order[from] = _order[to];
    _order[to] = photo;
    _crops[from] = CollageCrop.cover;
    _crops[to] = CollageCrop.cover;
    notifyListeners();
  }

  /// Asks the Quark to render the collage at [collageMaxSide] on its long
  /// side, as the preview shows it, and save it beside the first tile's
  /// photo. Throws what the service throws.
  Future<MontageResult> save() async {
    _isSaving = true;
    notifyListeners();
    try {
      final size = collagePixelSize(_aspect);
      final borderPx = collageBorderPixels(size, _border).round();
      return await _createCollage(
        tiles: [
          for (var i = 0; i < _layout.tiles.length; i++)
            _tileJson(i, size, borderPx.toDouble()),
        ],
        width: size.width.round(),
        height: size.height.round(),
        border: borderPx,
        borderColor: _hex(_borderColor),
      );
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  Map<String, Object?> _tileJson(int tile, Size size, double border) {
    final rect = _layout.tiles[tile];
    final photo = previews.photos[_order[tile]];
    final pixels = collageTileRect(rect, size, border);
    // Until a preview loads its shape is unknown, so the Quark centers it.
    final crop = previews[_order[tile]] == null
        ? null
        : _crops[tile].toRect(
            previews.aspect(_order[tile]),
            pixels.width / pixels.height,
          );
    return {
      ...photo.toJson(),
      'rect': _rectJson(rect),
      'crop': crop == null ? null : _rectJson(crop),
    };
  }

  static Map<String, double> _rectJson(Rect r) => {
    'x': r.left,
    'y': r.top,
    'w': r.width,
    'h': r.height,
  };

  static String _hex(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  @override
  void dispose() {
    previews
      ..removeListener(notifyListeners)
      ..dispose();
    super.dispose();
  }
}
