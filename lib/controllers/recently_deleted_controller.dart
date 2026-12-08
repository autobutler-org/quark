import 'package:flutter/foundation.dart';
import 'package:quark/models/trash_item.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/trash_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Photos page's Recently deleted view (#4180): the photos in the trash
/// of every device, newest deletion first, each to restore or delete for
/// good.
///
/// A photo-only view of the trash the Trash page shows, not a second trash:
/// it lists through `GET /api/v0/trash/photos`, which walks trashed folders
/// too, and restores and deletes through the same calls as the Trash page,
/// so the Quark decides what the account may see and touch. A restore is
/// announced by the Quark like an upload, so the library grid reloads on its
/// own.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class RecentlyDeletedController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  RecentlyDeletedController({
    Future<List<StorageDevice>> Function() listDevices =
        StorageService.listDevices,
    Future<List<TrashPhoto>> Function(String serial) listPhotos =
        TrashService.listPhotos,
    Future<List<String>> Function(String serial, List<TrashRef> items) restore =
        TrashService.restore,
    Future<int> Function(String serial, List<TrashRef> items)
        deletePermanently =
        TrashService.deletePermanently,
    Uri Function(String filePath, {String? serial, String? size}) thumbnailUrl =
        FilesService.constructThumbnailUrl,
    DateTime Function() clock = DateTime.now,
  }) : _listDevices = listDevices,
       _listPhotos = listPhotos,
       _restore = restore,
       _deletePermanently = deletePermanently,
       _thumbnailUrl = thumbnailUrl,
       _clock = clock;

  final Future<List<StorageDevice>> Function() _listDevices;
  final Future<List<TrashPhoto>> Function(String serial) _listPhotos;
  final Future<List<String>> Function(String serial, List<TrashRef> items)
  _restore;
  final Future<int> Function(String serial, List<TrashRef> items)
  _deletePermanently;
  final Uri Function(String filePath, {String? serial, String? size})
  _thumbnailUrl;
  final DateTime Function() _clock;

  List<TrashPhoto> _photos = const [];
  bool _loaded = false;
  Object? _error;
  final Set<String> _busyIds = {};

  /// Bumped by every [refresh], so an answer for an older one cannot land.
  int _generation = 0;

  /// The photos in the trash, in the package's terms, newest deletion first.
  List<TrashedPhotoItem> get photos {
    final now = _clock();
    return [
      for (final photo in _photos)
        TrashedPhotoItem(
          id: idOf(photo),
          name: photo.name,
          deletedDaysAgo: photo.daysSinceTrashed(now),
          daysLeft: photo.daysLeft(now),
        ),
    ];
  }

  /// How many photos the trash holds, for the sidebar's count, or null
  /// before the first listing.
  int? get count => _loaded ? _photos.length : null;

  /// Whether the first listing is still on its way.
  bool get isLoading => !_loaded && _error == null;

  /// Why the trash could not be listed, for the page to word, or null. A
  /// listing that fails with photos already showing keeps them and says
  /// nothing.
  Object? get error => _error;

  /// The ids of the photos a restore or delete is running for.
  Set<String> get busyIds => Set.unmodifiable(_busyIds);

  /// A photo's id: its device and where its thumbnail is, which is unique
  /// across every device's trash.
  static String idOf(TrashPhoto photo) =>
      '${photo.deviceSerial}|${photo.trashPath}';

  /// Where the photo [id]'s thumbnail comes from, or null for one no longer
  /// listed.
  Uri? thumbnailUrl(String id) {
    final photo = _byId(id);
    if (photo == null) return null;
    return _thumbnailUrl(photo.trashPath, serial: photo.deviceSerial);
  }

  /// Where the photo [id] would go back to, for the page's messages, or null.
  String? originalPathOf(String id) => _byId(id)?.originalPath;

  /// Lists the photos in every device's trash. A device whose trash cannot be
  /// listed is left out; only when none can be is it an [error].
  Future<void> refresh() async {
    final generation = ++_generation;
    Object? failure;
    List<TrashPhoto>? photos;
    try {
      final serials = await _serials();
      final results = await Future.wait(
        serials.map(
          (serial) => _listPhotos(serial).then<List<TrashPhoto>?>(
            (photos) => photos,
            onError: (Object e) {
              debugPrint('[recently_deleted_controller.dart] $serial: $e');
              failure = e;
              return null;
            },
          ),
        ),
      );
      final listed = results.nonNulls.toList();
      if (listed.isNotEmpty || failure == null) {
        photos = [for (final device in listed) ...device]
          ..sort((a, b) => b.trashedAt.compareTo(a.trashedAt));
      }
    } catch (e) {
      debugPrint('[recently_deleted_controller.dart] Error listing: $e');
      failure = e;
    }
    if (generation != _generation || isDisposed) return;
    if (photos != null) {
      _photos = photos;
      _loaded = true;
      _error = null;
    } else if (!_loaded) {
      _error = failure;
    }
    notifyListeners();
  }

  /// Puts the photo [id] back where it was deleted from. Throws what the
  /// Quark threw, such as a 409 when something is in its way, and leaves the
  /// photo listed.
  Future<void> restore(String id) =>
      _act(id, (photo) => _restore(photo.deviceSerial, [photo.ref]));

  /// Deletes the photo [id] for good. The page asks first. Throws what the
  /// Quark threw, and leaves the photo listed.
  Future<void> deleteForever(String id) =>
      _act(id, (photo) => _deletePermanently(photo.deviceSerial, [photo.ref]));

  /// Runs [call] on the photo [id], disabling its buttons meanwhile, and
  /// takes it off the list once it worked. Nothing runs for a photo already
  /// busy or no longer listed.
  Future<void> _act(String id, Future<void> Function(TrashPhoto) call) async {
    final photo = _byId(id);
    if (photo == null || !_busyIds.add(id)) return;
    notifyListeners();
    try {
      await call(photo);
      _photos = [
        for (final p in _photos)
          if (idOf(p) != id) p,
      ];
    } finally {
      _busyIds.remove(id);
      notifyListeners();
    }
  }

  /// The serials whose trash to list: every attached device, each once. A
  /// USB drive with no serial is left out, since the API reads the empty
  /// serial as the internal disk, the same rule as the Trash page.
  Future<List<String>> _serials() async {
    final devices = await _listDevices();
    if (devices.isEmpty) return const [''];
    final seen = <String>{};
    return [
      for (final d in devices)
        if ((d.isInternal || d.serial.isNotEmpty) && seen.add(d.serial))
          d.serial,
    ];
  }

  TrashPhoto? _byId(String id) {
    for (final photo in _photos) {
      if (idOf(photo) == id) return photo;
    }
    return null;
  }
}
