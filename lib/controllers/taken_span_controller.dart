import 'package:flutter/foundation.dart';
import 'package:quark/controllers/photos_controller.dart' show LoadedPhoto;
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/reload_pages.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The photos and videos the signed-in account can see that were taken
/// between [from] and [to], oldest first (#4830): the strip in a past
/// calendar event's details, and the page its See all opens.
///
/// The Quark matches the capture dates it has already read, so asking never
/// makes it read every photo; a photo it has not dated yet turns up on a
/// later ask. A span that has not started by [now] never asks.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class TakenSpanController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller over the span [from] to [to], [pageSize] photos at
  /// a time, talking to the real services unless overridden.
  TakenSpanController({
    required this.from,
    required this.to,
    this.pageSize = 100,
    DateTime Function() now = DateTime.now,
    Future<wire.PaginatedPhotosResponse> Function(
          DateTime from,
          DateTime to, {
          int offset,
          int limit,
        })
        getPhotos =
        FilesService.getPhotosTakenBetween,
    Future<Uint8List?> Function(String filePath, {String? serial})
        downloadBytes =
        FilesService.downloadFileBytes,
    Uri Function(String filePath, {String? serial, String? size}) thumbnailUrl =
        FilesService.constructThumbnailUrl,
    Uri Function(String filePath, {String? serial}) mediaUrl =
        FilesService.constructMediaUrl,
  }) : _now = now,
       _getPhotos = getPhotos,
       _downloadBytes = downloadBytes,
       _thumbnailUrl = thumbnailUrl,
       _mediaUrl = mediaUrl;

  /// When the span starts, inclusive.
  final DateTime from;

  /// When the span ends, exclusive.
  final DateTime to;

  /// How many photos one ask fetches.
  final int pageSize;

  final DateTime Function() _now;
  final Future<wire.PaginatedPhotosResponse> Function(
    DateTime from,
    DateTime to, {
    int offset,
    int limit,
  })
  _getPhotos;
  final Future<Uint8List?> Function(String filePath, {String? serial})
  _downloadBytes;
  final Uri Function(String filePath, {String? serial, String? size})
  _thumbnailUrl;
  final Uri Function(String filePath, {String? serial}) _mediaUrl;

  final List<wire.PhotoItem> _items = [];
  int _total = 0;
  bool _isLoading = false;
  bool _isLoadingMore = false;
  Object? _error;

  /// Whether the span has started, so photos could have been taken in it.
  bool get hasStarted => from.isBefore(_now());

  /// The photos loaded so far, oldest first, in the package's terms.
  List<PhotoItem> get photos => [
    for (final item in _items)
      PhotoItem(
        id: _id(item),
        name: item.fileName,
        hasLiveVideo: item.hasLiveVideo,
        isVideo: item.isVideo,
        duration: item.duration,
        projection: item.projection,
      ),
  ];

  /// How many photos were taken in the span, loaded or not.
  int get total => _total;

  /// Whether more photos than are loaded were taken in the span.
  bool get hasMore => _items.length < _total;

  /// Whether the first page is loading.
  bool get isLoading => _isLoading;

  /// Whether a further page is loading.
  bool get isLoadingMore => _isLoadingMore;

  /// Why the last load failed, or null. The caller words it.
  Object? get error => _error;

  /// Loads the first page, or nothing for a span that has not started.
  Future<void> load() async {
    if (!hasStarted) return;
    _isLoading = true;
    notifyListeners();
    try {
      var total = 0;
      final photos = await reloadPages(
        loaded: _items.length,
        pageSize: pageSize,
        fetch: (offset, limit) async {
          final page = await _getPhotos(from, to, offset: offset, limit: limit);
          total = page.total;
          return page.photos;
        },
      );
      _items
        ..clear()
        ..addAll({for (final p in photos) _id(p): p}.values);
      _total = total;
      _error = null;
    } catch (e) {
      _error = e;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Loads the next page, when there is one and nothing else is loading.
  Future<void> loadMore() async {
    if (_isLoading || _isLoadingMore || !hasMore) return;
    _isLoadingMore = true;
    notifyListeners();
    try {
      final page = await _getPhotos(
        from,
        to,
        offset: _items.length,
        limit: pageSize,
      );
      final known = {for (final item in _items) _id(item)};
      _items.addAll(page.photos.where((p) => !known.contains(_id(p))));
      _total = page.total;
    } catch (e) {
      _error = e;
    } finally {
      _isLoadingMore = false;
      notifyListeners();
    }
  }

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

  /// Where the item at [index] streams from when it is a video, or null for
  /// a photo or an index not loaded.
  ({Uri url, String name})? videoAt(int index) {
    if (index < 0 || index >= _items.length) return null;
    final item = _items[index];
    if (!item.isVideo) return null;
    return (
      url: _mediaUrl(item.relPath, serial: _serial(item)),
      name: item.fileName,
    );
  }

  /// Loads the photo at [index] for the viewer. Failures propagate so the
  /// viewer can offer a retry. A video loads no bytes.
  Future<LoadedPhoto> loadPhotoAt(int index) async {
    if (index < 0 || index >= _items.length) return (null, '', null, null);
    final item = _items[index];
    final serial = _serial(item);
    return (
      item.isVideo ? null : await _downloadBytes(item.relPath, serial: serial),
      item.fileName,
      item.relPath,
      serial,
    );
  }

  /// The index of the photo [id] among those loaded, or -1.
  int indexOf(String id) => _items.indexWhere((item) => _id(item) == id);

  wire.PhotoItem? _itemFor(String id) {
    final i = indexOf(id);
    return i < 0 ? null : _items[i];
  }

  static String? _serial(wire.PhotoItem item) =>
      item.serial.isEmpty ? null : item.serial;

  static String _id(wire.PhotoItem item) => '${item.serial}:${item.relPath}';
}
