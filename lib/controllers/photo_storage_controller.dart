import 'package:flutter/foundation.dart';
import 'package:quark/models/paginated_photos_response.dart' as api;
import 'package:quark/models/photo_storage_usage.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/photo_location.dart';
import 'package:quark/utils/reload_pages.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Everything the Photos storage view shows and does (#4189): where the
/// photo and video space went, per drive and, for an admin, per account; what
/// the trash holds; and the biggest items, a page at a time, with marking and
/// deleting them.
///
/// Nothing is promised before a delete. [deleteSelected] reports how much it
/// moved to the trash once it has, and the totals reload, so the trash line
/// shows the space that emptying it would give back.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class PhotoStorageController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  PhotoStorageController({
    Future<PhotoStorageUsage> Function() getUsage =
        FilesService.getPhotoStorageUsage,
    Future<api.PaginatedPhotosResponse> Function({int offset, int limit})
        getLargest =
        FilesService.getLargestPhotos,
    Future<List<StorageDevice>> Function() listDevices =
        StorageService.listDevices,
    Future<void> Function(
          String rootDir,
          String fileName, {
          String? deviceSerial,
        })
        deleteFile =
        FilesService.deleteFile,
    Uri Function(String filePath, {String? serial, String? size}) thumbnailUrl =
        FilesService.constructThumbnailUrl,
    this.pageSize = 50,
  }) : _getUsage = getUsage,
       _getLargest = getLargest,
       _listDevices = listDevices,
       _deleteFile = deleteFile,
       _thumbnailUrl = thumbnailUrl;

  final Future<PhotoStorageUsage> Function() _getUsage;
  final Future<api.PaginatedPhotosResponse> Function({int offset, int limit})
  _getLargest;
  final Future<List<StorageDevice>> Function() _listDevices;
  final Future<void> Function(
    String rootDir,
    String fileName, {
    String? deviceSerial,
  })
  _deleteFile;
  final Uri Function(String filePath, {String? serial, String? size})
  _thumbnailUrl;

  /// How many biggest items one page asks for.
  final int pageSize;

  /// What the internal drive is called, whatever its device is named, as
  /// the storage page words it.
  static const internalDriveName = 'Inside your Quark';

  /// What folders nobody owns are called in the per-account split.
  static const noOwnerName = 'No owner';

  PhotoStorageUsage? _usage;
  Map<String, String> _deviceNames = const {};
  final List<api.PhotoItem> _items = [];
  int _total = 0;
  final Set<String> _selected = {};
  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _isDeleting = false;
  Object? _error;

  /// The caller's usage on each drive.
  List<MediaUsageItem> get drives => [
    for (final d in _usage?.drives ?? const <DriveMediaUsage>[]) _drive(d),
  ];

  /// Each account's usage; empty unless the caller is an admin.
  List<AccountUsageItem> get accounts => [
    for (final a in _usage?.accounts ?? const <AccountMediaUsage>[])
      AccountUsageItem(
        id: a.name,
        name: a.name.isEmpty ? noOwnerName : a.name,
        drives: [for (final d in a.drives) _drive(d)],
      ),
  ];

  /// What the caller can see in every drive's trash, in bytes.
  int get trashBytes => _usage?.trashBytes ?? 0;

  /// The biggest items loaded so far, largest first.
  List<LargeMediaItem> get items => [
    for (final item in _items)
      LargeMediaItem(
        id: _id(item),
        name: item.fileName,
        sizeBytes: item.size,
        modified: DateTime.fromMillisecondsSinceEpoch(item.mtime * 1000),
        location: photoLocation(
          item.relPath,
          deviceName: item.serial.isEmpty ? null : _driveName(item.serial),
        ),
        isVideo: item.isVideo,
      ),
  ];

  /// Whether there are items past the ones loaded.
  bool get hasMore => _items.length < _total;

  /// The ids of the items marked for deletion.
  Set<String> get selectedIds => Set.unmodifiable(_selected);

  /// Whether the totals and the first page are loading.
  bool get isLoading => _isLoading;

  /// Whether a later page is loading.
  bool get isLoadingMore => _isLoadingMore;

  /// Whether marked items are being deleted.
  bool get isDeleting => _isDeleting;

  /// Why the last load failed, or null. The page words it.
  Object? get error => _error;

  /// The path and drive of the item [id], to open it or draw its thumbnail;
  /// null for an id not loaded.
  ({String relPath, String serial, bool isVideo})? itemFor(String id) {
    for (final item in _items) {
      if (_id(item) == id) {
        return (
          relPath: item.relPath,
          serial: item.serial,
          isVideo: item.isVideo,
        );
      }
    }
    return null;
  }

  /// The thumbnail of the item [id].
  Uri? thumbnailUrl(String id) {
    final item = itemFor(id);
    return item == null
        ? null
        : _thumbnailUrl(item.relPath, serial: item.serial);
  }

  /// Loads the totals and the first page of biggest items, keeping the marks
  /// on items still listed.
  Future<void> load() async {
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      final usage = await _getUsage();
      var total = 0;
      final photos = await reloadPages(
        loaded: _items.length,
        pageSize: pageSize,
        fetch: (offset, limit) async {
          final page = await _getLargest(offset: offset, limit: limit);
          total = page.total;
          return page.photos;
        },
      );
      _deviceNames = await _fetchDeviceNames();
      _usage = usage;
      _items
        ..clear()
        ..addAll({for (final p in photos) _id(p): p}.values);
      _total = total;
      final listed = {for (final item in _items) _id(item)};
      _selected.retainAll(listed);
    } catch (e) {
      _error = e;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Loads the next page of biggest items. A failure leaves the loaded ones
  /// in place and is reported as [error].
  Future<void> loadMore() async {
    if (_isLoadingMore || _isLoading || !hasMore) return;
    _isLoadingMore = true;
    notifyListeners();
    try {
      final page = await _getLargest(offset: _items.length, limit: pageSize);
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

  /// Flips whether the item [id] is marked.
  void toggle(String id) {
    if (!_selected.remove(id)) _selected.add(id);
    notifyListeners();
  }

  /// Clears every mark.
  void clearSelection() {
    if (_selected.isEmpty) return;
    _selected.clear();
    notifyListeners();
  }

  /// Moves every marked item to the trash, then reloads. Returns how many
  /// could not be deleted and how many bytes did move, so the page reports
  /// what happened rather than what was hoped for.
  Future<({int failed, int movedBytes})> deleteSelected() async {
    if (_selected.isEmpty || _isDeleting) return (failed: 0, movedBytes: 0);
    _isDeleting = true;
    notifyListeners();
    var failed = 0;
    var moved = 0;
    for (final item in [..._items]) {
      if (!_selected.contains(_id(item))) continue;
      final slash = item.relPath.lastIndexOf('/');
      try {
        await _deleteFile(
          slash < 0 ? '' : item.relPath.substring(0, slash),
          item.relPath.substring(slash + 1),
          deviceSerial: item.serial.isEmpty ? null : item.serial,
        );
        moved += item.size;
        _selected.remove(_id(item));
      } catch (_) {
        failed++;
      }
    }
    _isDeleting = false;
    await load();
    return (failed: failed, movedBytes: moved);
  }

  /// Plugged-in drives' names by serial. A failure falls back to the serial
  /// itself.
  Future<Map<String, String>> _fetchDeviceNames() async {
    try {
      return {
        for (final d in await _listDevices())
          if (d.serial.isNotEmpty) d.serial: d.name,
      };
    } catch (_) {
      return const {};
    }
  }

  String _driveName(String serial) =>
      serial.isEmpty ? internalDriveName : (_deviceNames[serial] ?? serial);

  MediaUsageItem _drive(DriveMediaUsage d) => MediaUsageItem(
    id: d.serial.isEmpty ? 'internal' : d.serial,
    label: _driveName(d.serial),
    photoBytes: d.photoBytes,
    photoCount: d.photoCount,
    videoBytes: d.videoBytes,
    videoCount: d.videoCount,
  );

  static String _id(api.PhotoItem item) => '${item.serial}:${item.relPath}';
}
