import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/photos_controller.dart'
    show LoadedPhoto, SelectionOutcome;
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/photo_visibility_service.dart';
import 'package:quark/services/private_photo_purge.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/thumbnail_version.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Everything the Archive and Private views show and do (#4487): the
/// signed-in account's archived photos, or its private collection, a page at
/// a time, newest first, with selection and the actions that take photos
/// out again.
///
/// The private collection answers 403 while it is locked. The controller
/// then reads as [isLocked], with nothing listed, until [unlock] opens it
/// with the account's password. [lock] closes it again, and so does
/// [leave], which the page calls as it goes. Either one forgets every copy
/// this device kept of the photos the view showed ([purgeCachedPhotos]).
///
/// The archive has no lock. Its selection can also move photos into the
/// private collection, which purges their cached copies the same way.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class PhotoCollectionController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller over [collection], talking to the real services
  /// unless overridden.
  PhotoCollectionController({
    required this.collection,
    Future<wire.PaginatedPhotosResponse> Function({
          int offset,
          int limit,
          PhotoSortField sort,
          PhotoSortOrder order,
          PhotoMark? collection,
        })
        getPhotos =
        FilesService.getPhotos,
    Future<void> Function(
          PhotoMark mark, {
          required bool marked,
          required List<({String serial, String relPath})> photos,
        })
        mark =
        PhotoVisibilityService.mark,
    Future<PrivateCollectionStatus> Function(String password) unlock =
        PhotoVisibilityService.unlock,
    Future<PrivateCollectionStatus> Function() lock =
        PhotoVisibilityService.lock,
    Future<void> Function(Iterable<PurgedPhoto> photos) purge =
        purgeCachedPhotos,
    Future<Uint8List?> Function(String filePath, {String? serial})
        downloadBytes =
        FilesService.downloadFileBytes,
    Uri Function(String filePath, {String? serial, String? size}) thumbnailUrl =
        FilesService.constructThumbnailUrl,
    Uri Function(String filePath, {String? serial}) mediaUrl =
        FilesService.constructMediaUrl,
    this.pageSize = 50,
  }) : _getPhotos = getPhotos,
       _mark = mark,
       _unlock = unlock,
       _lock = lock,
       _purge = purge,
       _downloadBytes = downloadBytes,
       _thumbnailUrl = thumbnailUrl,
       _mediaUrl = mediaUrl;

  /// Which collection this lists: [PhotoMark.archived] or
  /// [PhotoMark.private].
  final PhotoMark collection;

  /// How many photos one page asks for.
  final int pageSize;

  final Future<wire.PaginatedPhotosResponse> Function({
    int offset,
    int limit,
    PhotoSortField sort,
    PhotoSortOrder order,
    PhotoMark? collection,
  })
  _getPhotos;
  final Future<void> Function(
    PhotoMark mark, {
    required bool marked,
    required List<({String serial, String relPath})> photos,
  })
  _mark;
  final Future<PrivateCollectionStatus> Function(String password) _unlock;
  final Future<PrivateCollectionStatus> Function() _lock;
  final Future<void> Function(Iterable<PurgedPhoto> photos) _purge;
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
  Object? _loadMoreError;
  bool _locked = false;
  bool _unlocked = false;
  bool _isUnlocking = false;
  Object? _unlockError;
  bool _selectionMode = false;
  final Set<String> _selected = {};
  bool _acting = false;

  /// Every photo listed since the collection last locked, for the purge
  /// when it locks again.
  final Map<String, PurgedPhoto> _shown = {};

  /// Bumped by every [load] and [lock], so a page asked for before cannot
  /// land after them.
  int _generation = 0;

  /// Whether this is the private collection, which locks.
  bool get isPrivate => collection == PhotoMark.private;

  /// The photos listed so far, in the package's terms.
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

  /// How many photos the collection holds, pages not loaded yet included.
  int get total => _total;

  /// Whether there are photos past the ones loaded.
  bool get hasMore => _items.length < _total;

  /// Whether the first page is loading.
  bool get isLoading => _isLoading;

  /// Whether a later page is loading.
  bool get isLoadingMore => _isLoadingMore;

  /// Why the last load failed, or null. The page words it. A locked private
  /// collection is [isLocked], not an error.
  Object? get error => _error;

  /// Why the last [loadMore] failed, or null, kept separate from [error] so
  /// already loaded photos stay on screen.
  Object? get loadMoreError => _loadMoreError;

  /// Whether the private collection is closed and waits for the password.
  bool get isLocked => _locked;

  /// Whether the private collection has been confirmed unlocked (via [unlock]
  /// or a successful private listing). False initially, after an error, for
  /// the archive, and once locked.
  bool get isUnlocked => _unlocked;

  /// Whether a password is being checked.
  bool get isUnlocking => _isUnlocking;

  /// Why the last [unlock] failed, or null. The page words it.
  Object? get unlockError => _unlockError;

  /// Whether photos are being picked.
  bool get selectionMode => _selectionMode;

  /// The ids of the photos picked.
  Set<String> get selectedIds => Set.unmodifiable(_selected);

  /// Whether an action on the selection is running.
  bool get isActingOnSelection => _acting;

  /// The thumbnail of the photo [id], named by its version as the library
  /// names it, or null for an id not listed.
  Uri? thumbnailUrl(String id) {
    final item = _itemFor(id);
    if (item == null) return null;
    return withThumbnailVersion(
      _thumbnailUrl(item.relPath, serial: item.serial),
      _versionOf(item),
    );
  }

  /// The path and drive of the photo [id], for its thumbnail, or null.
  ({String path, String serial})? thumbnailSource(String id) {
    final item = _itemFor(id);
    return item == null ? null : (path: item.relPath, serial: item.serial);
  }

  /// Where the video at [index] streams from, and its name, or null when
  /// that item is a photo.
  ({Uri url, String name})? videoAt(int index) {
    if (index < 0 || index >= _items.length) return null;
    final item = _items[index];
    if (!item.isVideo) return null;
    return (
      url: _mediaUrl(
        item.relPath,
        serial: item.serial.isEmpty ? null : item.serial,
      ),
      name: item.fileName,
    );
  }

  /// Loads the photo at [index] for the viewer. Failures propagate so the
  /// viewer can offer a retry. A video loads no bytes.
  Future<LoadedPhoto> loadPhotoAt(int index) async {
    if (index < 0 || index >= _items.length) return (null, '', null, null);
    final item = _items[index];
    final serial = item.serial.isEmpty ? null : item.serial;
    if (item.isVideo) return (null, item.fileName, item.relPath, serial);
    return (
      await _downloadBytes(item.relPath, serial: serial),
      item.fileName,
      item.relPath,
      serial,
    );
  }

  /// Loads at least the first page — or through the pages already loaded on a
  /// refresh — keeping the picks still listed. A private collection that
  /// answers 403 reads as [isLocked].
  Future<void> load() async {
    final generation = ++_generation;
    _isLoading = true;
    _isLoadingMore = false;
    _error = null;
    _loadMoreError = null;
    notifyListeners();
    try {
      final want = math.max(pageSize, _items.length);
      final fetched = <wire.PhotoItem>[];
      final seen = <String>{};
      var offset = 0;
      var total = 0;
      while (offset < want) {
        final limit = math.min(pageSize, want - offset);
        final page = await _page(offset, limit: limit);
        if (generation != _generation) return;
        total = page.total;
        if (page.photos.isEmpty) break;
        for (final photo in page.photos) {
          if (seen.add(_id(photo))) fetched.add(photo);
        }
        offset += page.photos.length;
        if (offset >= total || page.photos.length < limit) break;
      }
      if (generation != _generation) return;
      _locked = false;
      _unlocked = isPrivate;
      _items
        ..clear()
        ..addAll(fetched);
      _total = total;
      _remember(fetched);
      _selected.retainAll({for (final item in _items) _id(item)});
      if (_selected.isEmpty) _selectionMode = false;
    } catch (e) {
      if (generation != _generation) return;
      if (_isLockedAnswer(e)) {
        await _closeLocally();
      } else {
        _error = e;
      }
    } finally {
      if (generation == _generation) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  /// Loads the next page. A failure leaves the loaded photos in place and is
  /// reported as [loadMoreError].
  Future<void> loadMore() async {
    if (_isLoadingMore || _isLoading || !hasMore || _locked) return;
    final generation = _generation;
    _isLoadingMore = true;
    _loadMoreError = null;
    notifyListeners();
    try {
      final page = await _page(_items.length);
      if (generation != _generation) return;
      final known = {for (final item in _items) _id(item)};
      _items.addAll(page.photos.where((p) => !known.contains(_id(p))));
      _total = page.total;
      _remember(page.photos);
    } catch (e) {
      if (generation != _generation) return;
      if (_isLockedAnswer(e)) {
        await _closeLocally();
      } else {
        _loadMoreError = e;
      }
    } finally {
      if (generation == _generation) {
        _isLoadingMore = false;
        notifyListeners();
      }
    }
  }

  /// Opens the private collection with [password], then lists it. A
  /// refusal is [unlockError] and leaves it locked.
  Future<void> unlock(String password) async {
    if (_isUnlocking || password.isEmpty) return;
    _isUnlocking = true;
    _unlockError = null;
    notifyListeners();
    try {
      final status = await _unlock(password);
      if (!status.unlocked) throw const ApiException(403, 'Still locked');
      _locked = false;
      _unlocked = isPrivate;
    } catch (e) {
      _unlockError = e;
      return;
    } finally {
      _isUnlocking = false;
      notifyListeners();
    }
    await load();
  }

  /// Closes the private collection on the Quark and forgets every copy
  /// this device kept of the photos it showed. Does nothing for the
  /// archive. Local lock and cache purge start immediately without waiting on
  /// the network; a failure to reach the Quark still closes the view here and
  /// the Quark closes the collection itself a few minutes later.
  Future<void> lock() async {
    if (!isPrivate) return;
    final purge = _closeLocally();
    Future<void> remote() async {
      try {
        await _lock();
      } catch (_) {
        // The unlock runs out on its own; the purge beside it is what matters
        // on this device.
      }
    }

    await Future.wait([purge, remote()]);
  }

  /// Called as the view goes away: locks the private collection, so leaving
  /// it is the same as tapping Lock.
  Future<void> leave() => lock();

  /// Starts picking photos, with [id] picked when given.
  void enterSelectionMode([String? id]) {
    _selectionMode = true;
    if (id != null) _selected.add(id);
    notifyListeners();
  }

  /// Stops picking and drops every pick.
  void exitSelectionMode() {
    _selectionMode = false;
    _selected.clear();
    notifyListeners();
  }

  /// Picks or unpicks the photo [id].
  void toggleSelection(String id) {
    if (!_selected.remove(id)) _selected.add(id);
    notifyListeners();
  }

  /// Picks every photo listed.
  void selectAll() {
    _selected.addAll(_items.map(_id));
    notifyListeners();
  }

  /// Unpicks every photo, staying in selection.
  void deselectAll() {
    _selected.clear();
    notifyListeners();
  }

  /// Takes this collection's mark off the selection: unarchives it, or takes
  /// it out of the private collection, which back in the library it joins.
  Future<SelectionOutcome> removeSelectedFromCollection() =>
      _markSelected(collection, marked: false);

  /// Moves the archived selection into the private collection, and forgets
  /// every copy this device kept of it. It stays archived too, and leaves
  /// the archive's listing, which shows private photos only in the private
  /// collection.
  Future<SelectionOutcome> moveSelectedToPrivate() =>
      _markSelected(PhotoMark.private, marked: true);

  /// Runs one mark over the selection, [PhotoVisibilityService.maxPhotos]
  /// at a time, drops what it moved from the list, and leaves only what
  /// failed picked. A 403 from a private collection that locked meanwhile
  /// closes the view.
  Future<SelectionOutcome> _markSelected(
    PhotoMark mark, {
    required bool marked,
  }) async {
    final picked = [
      for (final item in _items)
        if (_selected.contains(_id(item))) item,
    ];
    if (_acting || picked.isEmpty) return const SelectionOutcome();
    _acting = true;
    notifyListeners();
    final failed = <String>{};
    Object? error;
    const size = PhotoVisibilityService.maxPhotos;
    try {
      for (var i = 0; i < picked.length; i += size) {
        final batch = picked.sublist(i, (i + size).clamp(0, picked.length));
        try {
          await _mark(
            mark,
            marked: marked,
            photos: [
              for (final item in batch)
                (serial: item.serial, relPath: item.relPath),
            ],
          );
          if (mark == PhotoMark.private && marked) {
            await _purge([for (final item in batch) _purged(item)]);
          }
        } catch (e) {
          failed.addAll(batch.map(_id));
          error = e;
        }
      }
      final moved = {
        for (final item in picked)
          if (!failed.contains(_id(item))) _id(item),
      };
      _items.removeWhere((item) => moved.contains(_id(item)));
      _total = (_total - moved.length).clamp(0, _total);
      _selected.retainAll(failed);
      if (_selected.isEmpty) _selectionMode = false;
      if (isPrivate && _isLockedAnswer(error)) await _closeLocally();
      return SelectionOutcome(
        done: moved.length,
        failed: failed.length,
        error: error,
      );
    } finally {
      _acting = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  Future<wire.PaginatedPhotosResponse> _page(int offset, {int? limit}) =>
      _getPhotos(
        offset: offset,
        limit: limit ?? pageSize,
        sort: PhotoSortField.taken,
        order: PhotoSortOrder.desc,
        collection: collection,
      );

  /// Shows the locked prompt in place of the list, notifies listeners, and
  /// purges any private photos shown since the collection last locked.
  Future<void> _closeLocally() {
    _generation++;
    _locked = true;
    _unlocked = false;
    _items.clear();
    _total = 0;
    _selected.clear();
    _selectionMode = false;
    _error = null;
    _loadMoreError = null;
    _isLoading = false;
    _isLoadingMore = false;
    notifyListeners();
    return _purgeShown();
  }

  bool _isLockedAnswer(Object? error) =>
      isPrivate && error is ApiException && error.statusCode == 403;

  void _remember(List<wire.PhotoItem> items) {
    if (!isPrivate) return;
    for (final item in items) {
      _shown[_id(item)] = _purged(item);
    }
  }

  Future<void> _purgeShown() async {
    if (_shown.isEmpty) return;
    final shown = _shown.values.toList(growable: false);
    _shown.clear();
    await _purge(shown);
  }

  wire.PhotoItem? _itemFor(String id) {
    for (final item in _items) {
      if (_id(item) == id) return item;
    }
    return null;
  }

  static String? _versionOf(wire.PhotoItem item) => thumbnailVersion(
    item.mtime,
    item.rotationQuarters,
    keyFrame: item.keyFrameVersion,
    rawDevelop: item.rawDevelopVersion,
  );

  static PurgedPhoto _purged(wire.PhotoItem item) =>
      (serial: item.serial, relPath: item.relPath, version: _versionOf(item));

  static String _id(wire.PhotoItem item) => '${item.serial}:${item.relPath}';
}
