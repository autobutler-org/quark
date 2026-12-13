import 'package:flutter/foundation.dart';
import 'package:quark/services/photo_location_service.dart';

/// Sends a location change to the Quark, the signature of
/// [PhotoLocationService.change].
typedef ChangePhotoLocation =
    Future<void> Function(
      PhotoLocationChange change, {
      required List<({String serial, String relPath})> photos,
      double? latitude,
      double? longitude,
    });

/// Sets, removes or reverts where one photo or a selection was taken
/// (#4175), for the location dialog to watch.
///
/// The photos are fixed for the controller's life. [apply] sends one request
/// per [PhotoLocationService.maxPhotos] photos and reports whether every one
/// landed; while it runs [isSubmitting] is true, and a failure is kept in
/// [error] for the page to word with `Errors`.
class PhotoLocationController extends ChangeNotifier {
  /// A controller for [photos]. [changeLocation] defaults to the Quark.
  PhotoLocationController({
    required this.photos,
    ChangePhotoLocation changeLocation = PhotoLocationService.change,
  }) : _changeLocation = changeLocation;

  /// The photos every change applies to.
  final List<({String serial, String relPath})> photos;

  final ChangePhotoLocation _changeLocation;

  bool _isSubmitting = false;
  Object? _error;
  bool _disposed = false;

  /// Whether a change is on its way to the Quark.
  bool get isSubmitting => _isSubmitting;

  /// Why the last change failed, or null.
  Object? get error => _error;

  /// Applies [change] to every photo, at [latitude], [longitude] for
  /// [PhotoLocationChange.set]. Returns whether all of it landed; a batch
  /// that failed stops the rest and leaves its error in [error].
  Future<bool> apply(
    PhotoLocationChange change, {
    double? latitude,
    double? longitude,
  }) async {
    if (_isSubmitting || photos.isEmpty) return false;
    _isSubmitting = true;
    _error = null;
    _notify();
    try {
      const size = PhotoLocationService.maxPhotos;
      for (var i = 0; i < photos.length; i += size) {
        await _changeLocation(
          change,
          photos: photos.sublist(i, (i + size).clamp(0, photos.length)),
          latitude: latitude,
          longitude: longitude,
        );
      }
      return true;
    } catch (e) {
      _error = e;
      return false;
    } finally {
      _isSubmitting = false;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
