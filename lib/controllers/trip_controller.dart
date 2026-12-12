import 'package:flutter/foundation.dart';
import 'package:quark/controllers/photos_controller.dart'
    show LoadedPhoto, SelectionOutcome;
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/trip.dart';
import 'package:quark/services/album_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/trips_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/trip_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One trip's photos and what can be done with it (#4187): rename it, hide it
/// from the Trips list or show it again, and save it as a normal album of
/// pointers to its photos. A trip is a view, so none of that moves a file.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class TripController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller over the trip [tripId], talking to the real
  /// services unless overridden.
  TripController({
    required this.tripId,
    Future<Trip> Function(String id) getTrip = TripsService.getTrip,
    Future<void> Function(
          String id, {
          required String name,
          required bool hidden,
        })
        setOverride =
        TripsService.setOverride,
    Future<PhotoAlbum> Function(String name, {int? parentId}) createAlbum =
        AlbumService.createAlbum,
    Future<bool> Function(
          int albumId, {
          required String deviceSerial,
          required String relPath,
        })
        addPhotoToAlbum =
        AlbumService.addPhotoToAlbum,
    Future<Uint8List?> Function(String filePath, {String? serial})
        downloadBytes =
        FilesService.downloadFileBytes,
    Uri Function(String filePath, {String? serial, String? size}) thumbnailUrl =
        FilesService.constructThumbnailUrl,
  }) : _getTrip = getTrip,
       _setOverride = setOverride,
       _createAlbum = createAlbum,
       _addPhotoToAlbum = addPhotoToAlbum,
       _downloadBytes = downloadBytes,
       _thumbnailUrl = thumbnailUrl;

  /// The day the trip started, its id.
  final String tripId;

  final Future<Trip> Function(String id) _getTrip;
  final Future<void> Function(
    String id, {
    required String name,
    required bool hidden,
  })
  _setOverride;
  final Future<PhotoAlbum> Function(String name, {int? parentId}) _createAlbum;
  final Future<bool> Function(
    int albumId, {
    required String deviceSerial,
    required String relPath,
  })
  _addPhotoToAlbum;
  final Future<Uint8List?> Function(String filePath, {String? serial})
  _downloadBytes;
  final Uri Function(String filePath, {String? serial, String? size})
  _thumbnailUrl;

  Trip? _trip;
  bool _isLoading = false;
  bool _isBusy = false;
  Object? _error;

  /// The trip, or null before it loads.
  Trip? get trip => _trip;

  /// What the trip is called on screen.
  String get title {
    final trip = _trip;
    return trip == null ? 'Trip' : TripText.title(trip);
  }

  /// Whether the trip is loading.
  bool get isLoading => _isLoading;

  /// Whether a rename, hide or save is running.
  bool get isBusy => _isBusy;

  /// Why the last load failed, or null. The page words it.
  Object? get error => _error;

  /// The trip's photos, oldest first, in the package's terms.
  List<PhotoItem> get photos => [
    for (final item in _trip?.photos ?? const <wire.PhotoItem>[])
      PhotoItem(
        id: _id(item),
        name: item.fileName,
        hasLiveVideo: item.hasLiveVideo,
        projection: item.projection,
      ),
  ];

  /// The thumbnail of the photo [id], or null for an id not listed.
  Uri? thumbnailUrl(String id) {
    final item = _itemFor(id);
    return item == null
        ? null
        : _thumbnailUrl(item.relPath, serial: item.serial);
  }

  /// The path and drive of the photo [id], for its thumbnail, or null.
  ({String path, String serial})? thumbnailSource(String id) {
    final item = _itemFor(id);
    return item == null ? null : (path: item.relPath, serial: item.serial);
  }

  /// Loads the photo at [index] for the viewer. Failures propagate so the
  /// viewer can offer a retry.
  Future<LoadedPhoto> loadPhotoAt(int index) async {
    final items = _trip?.photos ?? const <wire.PhotoItem>[];
    if (index < 0 || index >= items.length) return (null, '', null, null);
    final item = items[index];
    final serial = item.serial.isEmpty ? null : item.serial;
    return (
      await _downloadBytes(item.relPath, serial: serial),
      item.fileName,
      item.relPath,
      serial,
    );
  }

  /// Loads the trip and its photos.
  Future<void> load() async {
    _isLoading = true;
    notifyListeners();
    try {
      _trip = await _getTrip(tripId);
      _error = null;
    } catch (e) {
      _error = e;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Names the trip [name]; an empty name goes back to the place or dates.
  /// Throws what the Quark threw.
  Future<void> rename(String name) =>
      _override(name: name.trim(), hidden: _trip?.hidden ?? false);

  /// Hides the trip from the Trips list, or shows it again. Throws what the
  /// Quark threw.
  Future<void> setHidden(bool hidden) =>
      _override(name: _trip?.name ?? '', hidden: hidden);

  Future<void> _override({required String name, required bool hidden}) =>
      _busy(() async {
        await _setOverride(tripId, name: name, hidden: hidden);
        await load();
      });

  /// Saves the trip as a new album named [name] holding every photo on it,
  /// and says how many went in. Throws what the Quark threw when the album
  /// itself cannot be made.
  Future<SelectionOutcome> saveAsAlbum(String name) async {
    var outcome = const SelectionOutcome();
    await _busy(() async {
      final album = await _createAlbum(name);
      var done = 0, failed = 0;
      Object? error;
      for (final item in _trip?.photos ?? const <wire.PhotoItem>[]) {
        try {
          await _addPhotoToAlbum(
            album.id,
            deviceSerial: item.serial,
            relPath: item.relPath,
          );
          done++;
        } catch (e) {
          failed++;
          error ??= e;
        }
      }
      outcome = SelectionOutcome(done: done, failed: failed, error: error);
    });
    return outcome;
  }

  Future<void> _busy(Future<void> Function() run) async {
    _isBusy = true;
    notifyListeners();
    try {
      await run();
    } finally {
      _isBusy = false;
      notifyListeners();
    }
  }

  wire.PhotoItem? _itemFor(String id) {
    for (final item in _trip?.photos ?? const <wire.PhotoItem>[]) {
      if (_id(item) == id) return item;
    }
    return null;
  }

  static String _id(wire.PhotoItem item) => '${item.serial}:${item.relPath}';
}
