import 'package:flutter/foundation.dart';
import 'package:quark/models/photo_date.dart';
import 'package:quark/services/photo_dates_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

typedef AdjustPhotoDatesFn =
    Future<PhotoDatesResult> Function(
      List<({String serial, String relPath})> photos,
      PhotoDateAction action,
    );

/// State behind correcting a photo's capture date (#4174), for one photo in
/// the viewer or a whole selection: whether a change is running, the last
/// change's result, and Undo.
///
/// The Quark changes no file; it keeps each correction beside the photo and
/// returns what was there before, which [undo] sends back. A selection
/// larger than one request takes is sent in parts, and Undo puts back every
/// part. The service call arrives as a function parameter defaulting to
/// [PhotoDatesService.adjust], so a test passes a fake. Failures come back
/// raw in [error]; the page words them with `Errors.message`.
class PhotoDatesController extends ChangeNotifier with SafeNotifier {
  PhotoDatesController({
    AdjustPhotoDatesFn adjust = PhotoDatesService.adjust,
    this.maxPerRequest = PhotoDatesService.maxPhotos,
  }) : _adjust = adjust;

  final AdjustPhotoDatesFn _adjust;

  /// The most photos sent in one request.
  final int maxPerRequest;

  bool _busy = false;
  Object? _error;
  PhotoDatesResult? _last;

  /// Whether a change or an Undo is running.
  bool get busy => _busy;

  /// What the last change or Undo failed with, null when it did not.
  Object? get error => _error;

  /// The last change made, null before any or after it was undone.
  PhotoDatesResult? get last => _last;

  /// Whether [undo] has something to put back.
  bool get canUndo => !_busy && (_last?.previous.isNotEmpty ?? false);

  /// Applies [action] to [photos]. Answers the result, or null when it
  /// failed or another change is running; [error] says why.
  Future<PhotoDatesResult?> apply(
    List<({String serial, String relPath})> photos,
    PhotoDateAction action,
  ) async {
    if (_busy || photos.isEmpty) return null;
    final result = await _run([
      for (var i = 0; i < photos.length; i += maxPerRequest)
        () => _adjust(
          photos.sublist(i, (i + maxPerRequest).clamp(0, photos.length)),
          action,
        ),
    ]);
    if (result != null) _last = result;
    notifyListeners();
    return result;
  }

  /// Puts back what the last change replaced. Answers the result, or null
  /// when there is nothing to undo or it failed.
  Future<PhotoDatesResult?> undo() async {
    final previous = _last?.previous;
    if (_busy || previous == null || previous.isEmpty) return null;
    final result = await _run([
      for (var i = 0; i < previous.length; i += maxPerRequest)
        () => _adjust(
          const [],
          PhotoDateAction.restore(
            previous.sublist(i, (i + maxPerRequest).clamp(0, previous.length)),
          ),
        ),
    ]);
    if (result != null) _last = null;
    notifyListeners();
    return result;
  }

  /// Runs [parts] in order and merges their results; null on the first
  /// failure, which leaves the parts before it applied.
  Future<PhotoDatesResult?> _run(
    List<Future<PhotoDatesResult> Function()> parts,
  ) async {
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      var merged = const PhotoDatesResult();
      for (final part in parts) {
        merged = merged.merge(await part());
      }
      return merged;
    } catch (e) {
      _error = e;
      return null;
    } finally {
      _busy = false;
    }
  }
}
