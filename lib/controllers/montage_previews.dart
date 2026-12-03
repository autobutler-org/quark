import 'package:flutter/foundation.dart';
import 'package:quark/models/montage_photo.dart';
import 'package:quark/services/photo_montage_service.dart';
import 'package:quark/utils/montage_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/task_pool.dart';

/// Loads a montage photo's preview.
typedef LoadMontagePreview = Future<MontagePreview> Function(MontagePhoto);

/// The previews a collage or animated GIF editor draws from, loaded a few at
/// a time (#4190). A photo whose preview does not load — a HEIC, which the
/// Quark has no decoder for — stays null and is drawn as a blank square; the
/// Quark names it again if it cannot render it either.
class MontagePreviews extends ChangeNotifier with SafeNotifier {
  /// Creates the previews of [photos], none loaded yet.
  MontagePreviews(
    this.photos, {
    LoadMontagePreview loadPreview = PhotoMontageService.loadPreview,
  }) : _loadPreview = loadPreview;

  /// The photos, in the order they were picked.
  final List<MontagePhoto> photos;
  final LoadMontagePreview _loadPreview;
  final Map<int, MontagePreview> _loaded = {};
  TaskPool<int>? _pool;

  /// The preview of photo [index], or null while it loads or when it cannot.
  MontagePreview? operator [](int index) => _loaded[index];

  /// Photo [index]'s width over its height; 1 until its preview loads.
  double aspect(int index) => _loaded[index]?.aspect ?? 1;

  /// Loads every preview, telling listeners as each arrives.
  Future<void> load() async {
    if (isDisposed) return;
    final pool = TaskPool<int>(
      concurrency: MontageConfig.previewConcurrency,
      worker: (index) async {
        if (isDisposed) return;
        try {
          final preview = await _loadPreview(photos[index]);
          if (isDisposed) return;
          _loaded[index] = preview;
          notifyListeners();
        } catch (_) {
          // Left blank; see the class doc.
        }
      },
    );
    _pool = pool;
    for (var i = 0; i < photos.length; i++) {
      pool.add(i);
    }
    try {
      await pool.drain();
    } finally {
      if (identical(_pool, pool)) _pool = null;
    }
  }

  @override
  void dispose() {
    _pool?.clear();
    super.dispose();
  }
}
