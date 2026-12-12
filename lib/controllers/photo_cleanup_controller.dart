import 'package:flutter/foundation.dart';
import 'package:quark/models/cleanup_queue.dart';
import 'package:quark/models/duplicate_group.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/carry_summary.dart' as carry;
import 'package:quark/utils/photo_location.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Everything the cleanup review shows and does (#3500): bursts, screenshots
/// and very large videos, which of them are marked, and deleting them.
///
/// Nothing is marked until the user marks it, and nothing is suggested: the
/// user picks every item, and in a burst every frame, to delete. A burst
/// always keeps one frame; [toggle] refuses to mark its last. Deleting a
/// burst frame merges it into the first frame its burst keeps (#4185), so a
/// favorite or album membership is not lost with it; a screenshot or video
/// is deleted as a file. Both move to the trash.
///
/// Space is never promised: [deleteSelected] reports how much moved to the
/// trash once it has.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class PhotoCleanupController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  PhotoCleanupController({
    Future<CleanupQueue> Function() getQueue = FilesService.getCleanupQueue,
    Future<List<StorageDevice>> Function() listDevices =
        StorageService.listDevices,
    Future<void> Function({
          required DuplicateCopy keep,
          required DuplicateCopy delete,
        })
        mergeDuplicate =
        FilesService.mergeDuplicate,
    Future<void> Function(
          String rootDir,
          String fileName, {
          String? deviceSerial,
        })
        deleteFile =
        FilesService.deleteFile,
    Uri Function(String filePath, {String? serial, String? size}) thumbnailUrl =
        FilesService.constructThumbnailUrl,
  }) : _getQueue = getQueue,
       _listDevices = listDevices,
       _mergeDuplicate = mergeDuplicate,
       _deleteFile = deleteFile,
       _thumbnailUrl = thumbnailUrl;

  final Future<CleanupQueue> Function() _getQueue;
  final Future<List<StorageDevice>> Function() _listDevices;
  final Future<void> Function({
    required DuplicateCopy keep,
    required DuplicateCopy delete,
  })
  _mergeDuplicate;
  final Future<void> Function(
    String rootDir,
    String fileName, {
    String? deviceSerial,
  })
  _deleteFile;
  final Uri Function(String filePath, {String? serial, String? size})
  _thumbnailUrl;

  CleanupQueue _queue = const CleanupQueue();
  Map<String, String> _deviceNames = const {};
  final Map<String, CleanupItem> _items = {};
  final Set<String> _selected = {};
  bool _isLoading = false;
  bool _isDeleting = false;
  Object? _error;

  /// The bursts, as the package list shows them.
  List<CleanupBurstSet> get bursts => [
    for (final burst in _queue.bursts)
      CleanupBurstSet(
        id: burst.first.id,
        frames: [
          for (final frame in burst)
            DuplicatePhotoItem(
              id: frame.id,
              name: frame.fileName,
              location: _location(frame),
            ),
        ],
      ),
  ];

  /// How many bursts there are, listed or not.
  int get burstTotal => _queue.burstTotal;

  /// The screenshots, as the package list shows them.
  List<LargeMediaItem> get screenshots => [
    for (final item in _queue.screenshots) _row(item),
  ];

  /// How many screenshots there are, listed or not.
  int get screenshotTotal => _queue.screenshotTotal;

  /// The very large videos, as the package list shows them.
  List<LargeMediaItem> get largeVideos => [
    for (final item in _queue.largeVideos) _row(item),
  ];

  /// How many very large videos there are, listed or not.
  int get largeVideoTotal => _queue.largeVideoTotal;

  /// The ids marked for deletion.
  Set<String> get selectedIds => Set.unmodifiable(_selected);

  /// The marked items' sizes added up.
  int get selectedBytes =>
      _selected.fold(0, (sum, id) => sum + (_items[id]?.size ?? 0));

  /// Whether the review is loading.
  bool get isLoading => _isLoading;

  /// Whether marked items are being deleted.
  bool get isDeleting => _isDeleting;

  /// Why the last load failed, or null. The page words it.
  Object? get error => _error;

  /// What deleting the marked frames carries onto each burst's kept frame,
  /// one sentence per burst with anything to carry.
  List<String> get carrySummary => [
    for (final burst in _queue.bursts)
      if (_keptFrame(burst) case final keep?)
        ?carry.carrySummary(keep.copy, [
          for (final frame in burst)
            if (_selected.contains(frame.id)) frame.copy,
        ]),
  ];

  /// The path and drive of the item [id], to open it or draw its thumbnail;
  /// null for an id not listed.
  ({String relPath, String serial})? itemFor(String id) {
    final item = _items[id];
    return item == null
        ? null
        : (relPath: item.copy.relPath, serial: item.copy.deviceSerial);
  }

  /// The thumbnail of the item [id].
  Uri? thumbnailUrl(String id) {
    final item = itemFor(id);
    return item == null
        ? null
        : _thumbnailUrl(item.relPath, serial: item.serial);
  }

  /// Loads the review, keeping the marks on items still listed, as long as
  /// every burst still keeps a frame.
  Future<void> load() async {
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      final queue = await _getQueue();
      _deviceNames = await _fetchDeviceNames(queue);
      _queue = queue;
      _items
        ..clear()
        ..addEntries(
          [
            for (final burst in queue.bursts) ...burst,
            ...queue.screenshots,
            ...queue.largeVideos,
          ].map((item) => MapEntry(item.id, item)),
        );
      _selected.retainAll(_items.keys);
      for (final burst in queue.bursts) {
        if (burst.every((f) => _selected.contains(f.id))) {
          _selected.remove(burst.first.id);
        }
      }
    } catch (e) {
      _error = e;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Flips whether the item [id] is marked, refusing to mark a burst's last
  /// kept frame.
  void toggle(String id) {
    if (!_items.containsKey(id)) return;
    if (!_selected.remove(id)) {
      final burst = _burstOf(id);
      if (burst != null &&
          burst.where((f) => !_selected.contains(f.id)).length <= 1) {
        return;
      }
      _selected.add(id);
    }
    notifyListeners();
  }

  /// Clears every mark.
  void clearSelection() {
    if (_selected.isEmpty) return;
    _selected.clear();
    notifyListeners();
  }

  /// Moves every marked item to the trash, then reloads. A burst frame is
  /// merged into the first frame its burst keeps; anything else is deleted
  /// as a file. Returns how many could not be deleted and how many bytes did
  /// move, so the page reports what happened rather than what was hoped for.
  Future<({int failed, int movedBytes})> deleteSelected() async {
    if (_selected.isEmpty || _isDeleting) return (failed: 0, movedBytes: 0);
    _isDeleting = true;
    notifyListeners();
    var failed = 0;
    var moved = 0;
    Future<void> attempt(
      CleanupItem item,
      Future<void> Function() delete,
    ) async {
      try {
        await delete();
        moved += item.size;
        _selected.remove(item.id);
      } catch (_) {
        failed++;
      }
    }

    for (final burst in _queue.bursts) {
      final keep = _keptFrame(burst);
      if (keep == null) continue;
      for (final frame in burst.where((f) => _selected.contains(f.id))) {
        await attempt(
          frame,
          () => _mergeDuplicate(keep: keep.copy, delete: frame.copy),
        );
      }
    }
    for (final item in [..._queue.screenshots, ..._queue.largeVideos]) {
      if (!_selected.contains(item.id)) continue;
      final path = item.copy.relPath;
      final slash = path.lastIndexOf('/');
      await attempt(
        item,
        () => _deleteFile(
          slash < 0 ? '' : path.substring(0, slash),
          path.substring(slash + 1),
          deviceSerial: item.copy.deviceSerial.isEmpty
              ? null
              : item.copy.deviceSerial,
        ),
      );
    }
    _isDeleting = false;
    await load();
    return (failed: failed, movedBytes: moved);
  }

  /// The frame [burst]'s marked frames merge into: the first one left
  /// unmarked. Null when nothing in it is marked.
  CleanupItem? _keptFrame(List<CleanupItem> burst) {
    if (!burst.any((f) => _selected.contains(f.id))) return null;
    for (final frame in burst) {
      if (!_selected.contains(frame.id)) return frame;
    }
    return null;
  }

  /// The burst holding the frame [id], or null for a screenshot or video.
  List<CleanupItem>? _burstOf(String id) {
    for (final burst in _queue.bursts) {
      if (burst.any((f) => f.id == id)) return burst;
    }
    return null;
  }

  LargeMediaItem _row(CleanupItem item) => LargeMediaItem(
    id: item.id,
    name: item.fileName,
    sizeBytes: item.size,
    modified: DateTime.fromMillisecondsSinceEpoch(item.mtime * 1000),
    location: _location(item),
    isVideo: item.isVideo,
  );

  String _location(CleanupItem item) {
    final serial = item.copy.deviceSerial;
    return photoLocation(
      item.copy.relPath,
      deviceName: serial.isEmpty ? null : _deviceNames[serial] ?? serial,
    );
  }

  /// Device names by serial, fetched only when an item is on a drive other
  /// than the internal one. A failure falls back to the folder alone.
  Future<Map<String, String>> _fetchDeviceNames(CleanupQueue queue) async {
    final onDevices = [
      for (final burst in queue.bursts) ...burst,
      ...queue.screenshots,
      ...queue.largeVideos,
    ].any((item) => item.copy.deviceSerial.isNotEmpty);
    if (!onDevices) return const {};
    try {
      return {
        for (final d in await _listDevices())
          if (d.serial.isNotEmpty) d.serial: d.name,
      };
    } catch (_) {
      return const {};
    }
  }
}
