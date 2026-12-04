import 'package:flutter/foundation.dart';
import 'package:quark/controllers/montage_previews.dart';
import 'package:quark/models/montage_photo.dart';
import 'package:quark/services/photo_montage_service.dart';
import 'package:quark/utils/montage_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Saves an animated GIF through the Quark.
typedef CreateAnimation =
    Future<MontageResult> Function({
      required List<MontagePhoto> photos,
      required Duration frameDelay,
      required bool bounce,
    });

/// The animated GIF editor's state (#4190): the order the photos play in,
/// how long each shows, and whether it loops or bounces.
///
/// The preview plays [previews]; [save] asks the Quark to render the GIF
/// from the originals, in the same order at the same speed.
class AnimationEditorController extends ChangeNotifier with SafeNotifier {
  /// Creates the editor for [photos], two to thirty of them, in the order
  /// they were picked.
  AnimationEditorController({
    required List<MontagePhoto> photos,
    LoadMontagePreview loadPreview = PhotoMontageService.loadPreview,
    CreateAnimation createAnimation = PhotoMontageService.createAnimation,
  }) : previews = MontagePreviews(photos, loadPreview: loadPreview),
       _createAnimation = createAnimation,
       _order = [for (var i = 0; i < photos.length; i++) i] {
    previews.addListener(notifyListeners);
  }

  /// The photos' previews, by the index they were picked at.
  final MontagePreviews previews;
  final CreateAnimation _createAnimation;
  final List<int> _order;
  Duration _frameDelay = MontageConfig.defaultFrameDelay;
  bool _bounce = false;
  bool _isSaving = false;

  /// How many photos play.
  int get frameCount => _order.length;

  /// The photo index shown at frame [frame].
  int photoAt(int frame) => _order[frame];

  /// How long each photo shows.
  Duration get frameDelay => _frameDelay;

  /// Whether the photos play forward and then back.
  bool get bounce => _bounce;

  /// Whether the Quark is rendering the GIF.
  bool get isSaving => _isSaving;

  /// The frame's shape: the first photo's, which the Quark sizes the GIF by.
  double get frameAspect => previews.aspect(_order.first);

  /// Moves the photo at frame [from] to frame [to].
  void reorder(int from, int to) {
    _order.insert(to, _order.removeAt(from));
    notifyListeners();
  }

  /// Sets how long each photo shows.
  void setFrameDelay(Duration delay) {
    _frameDelay = delay;
    notifyListeners();
  }

  /// Sets whether the photos play forward and then back.
  void setBounce(bool bounce) {
    _bounce = bounce;
    notifyListeners();
  }

  /// Asks the Quark to render the GIF and save it beside the first photo.
  /// Throws what the service throws.
  Future<MontageResult> save() async {
    _isSaving = true;
    notifyListeners();
    try {
      return await _createAnimation(
        photos: [for (final i in _order) previews.photos[i]],
        frameDelay: _frameDelay,
        bounce: _bounce,
      );
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    previews
      ..removeListener(notifyListeners)
      ..dispose();
    super.dispose();
  }
}
