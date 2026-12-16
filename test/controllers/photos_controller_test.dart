import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:photo_manager/photo_manager.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/photo_bytes_cache.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/models/auto_add_rule.dart';
import 'package:quark/models/collection_rules.dart';
import 'package:quark/models/download_strip.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/photo_timeline.dart';
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/listing_snapshot_store.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/memory_listing_snapshot_store.dart';

wire.PhotoItem _wirePhoto(
  int i, {
  String serial = 'sd1',
  int mtime = 0,
  int? takenAt,
  bool isVideo = false,
  String? stackId,
  String? stackKind,
}) => wire.PhotoItem(
  relPath: isVideo ? 'camera/$i.mp4' : 'camera/$i.jpg',
  fileName: isVideo ? '$i.mp4' : '$i.jpg',
  size: 1,
  mtime: mtime,
  serial: serial,
  hasLiveVideo: i == 0,
  projection: i == 2 ? PanoramaKind.sphere : null,
  takenAt: takenAt,
  isVideo: isVideo,
  duration: isVideo ? const Duration(seconds: 42) : null,
  stackId: stackId,
  stackKind: stackKind,
);

PhotoAlbum _album(int id, String name, {String? smartType, int count = 0}) =>
    PhotoAlbum(
      id: id,
      name: name,
      smartType: smartType,
      createdAt: DateTime(2024),
      updatedAt: DateTime(2024),
      itemCount: count,
    );

/// A one-byte picked photo with no path on disk, so it uploads from bytes.
final class _Picked extends PlatformFile {
  _Picked(this.name);

  @override
  final String name;

  final Uint8List _bytes = Uint8List.fromList([1]);

  @override
  Uri get uri => Uri.parse('memory:$name');

  // The controller never asks for one, and cross_file is not a dependency
  // of the app to name its type.
  @override
  get xFile => throw UnimplementedError();

  @override
  int? lengthSync() => _bytes.length;

  @override
  Future<int> length() async => _bytes.length;

  @override
  Future<Uint8List> readAsBytes() async => _bytes;

  @override
  Stream<Uint8List> readAsByteStream() => Stream.value(_bytes);
}

PlatformFile _picked(String name) => _Picked(name);

/// A pick the native picker hands over as a path on disk.
final class _PickedAt extends _Picked {
  _PickedAt(super.name, this.path);

  @override
  final String path;
}

StorageDevice _device(String serial, {bool enabled = true}) => StorageDevice(
  name: serial,
  devicePath: '/dev/$serial',
  mountPoint: '/mnt/$serial',
  fileSystem: 'ext4',
  totalBytes: 1,
  usedBytes: 0,
  availableBytes: 1,
  isInternal: false,
  isEnabled: enabled,
  serial: serial,
);

/// A Quark with [total] photos, served [PhotosController.pageSize] at a time,
/// and one device photo. Every call is recorded in [calls].
class _FakeQuark {
  _FakeQuark({this.total = 3});

  int total;
  String? host = 'https://quark.local';

  /// The location choice each download was given (#4496), and whether the
  /// Quark answers that the location stayed.
  final strips = <DownloadStrip?>[];
  bool keepsLocation = false;

  /// The storage devices the Quark lists.
  List<StorageDevice> devices = [_device('a'), _device('b', enabled: false)];
  Object? photosError;
  Object? favoriteError;
  Set<String> favorites = {};

  /// The photos carrying each tag, by tag id (#3567).
  Map<int, Set<int>> tagged = {};

  /// Photos hidden by archive/private or deletion in tests.
  final Set<String> hidden = {};

  /// Whether [deleteFile] and [deleteFiles] hide deleted photos from listings.
  bool removeOnDelete = false;

  /// Whether photo i passes [filter]'s favorites and tags, as the Quark
  /// decides it (#3567). Its `q` is the search's, matched separately.
  bool keeps(int i, PhotoFilter filter) =>
      !hidden.contains('${serialOf(i)}:camera/$i.jpg') &&
      (!filter.favorites ||
          favorites.contains('${serialOf(i)}:camera/$i.jpg')) &&
      filter.tagIds.every((tag) => tagged[tag]?.contains(i) ?? false);

  /// [filter]'s favorites and tags as a recorded call shows them.
  static String filterLabel(PhotoFilter filter) => [
    if (filter.favorites) ', favorite',
    if (filter.tagIds.isNotEmpty) ', tags: ${filter.tagIds.join(',')}',
  ].join();

  /// Each album photo's caption, by path, which an album's search matches
  /// as the Quark's does (#4176).
  Map<String, String> captions = {};

  /// Whether [path]'s file name or caption contains [q], ignoring case, the
  /// way the Quark's search matches an album's items.
  bool _matchesQuery(String path, String q) {
    final query = q.trim().toLowerCase();
    if (query.isEmpty) return true;
    return path.split('/').last.toLowerCase().contains(query) ||
        (captions[path]?.toLowerCase().contains(query) ?? false);
  }

  /// The filter the last listing, month count and album items were asked
  /// with (#3567).
  PhotoFilter? lastPhotosFilter;
  PhotoFilter? lastTimelineFilter;
  PhotoFilter? lastAlbumItemsFilter;
  List<PhotoAlbum> albums = [
    _album(1, 'Trips'),
    _album(2, 'Inbox', smartType: 'inbox'),
    _album(3, 'Favorites', smartType: 'favorites'),
  ];
  Map<int, List<String>> albumFiles = {
    1: ['camera/1.jpg'],
  };
  Object? albumItemsError;

  /// Whether the Quark refuses to save an album's order (#4194).
  bool failReorder = false;

  /// Whether each album's count is the number of its files, the way the
  /// Quark counts, rather than what [albums] says.
  bool countFiles = false;

  /// The modified time, in seconds, the Quark reports for photo i.
  int Function(int i) mtimeOf = (_) => 0;

  /// The capture date, in seconds, the Quark reports for photo i, or null
  /// when it has none (#2592).
  int? Function(int i) takenOf = (_) => null;

  /// What the Quark's month count throws instead of answering (#4494).
  Object? timelineError;

  /// Overrides the device assets returned by loadDeviceAssets.
  List<AssetEntity> deviceAssets = [
    AssetEntity(id: 'dev1', typeInt: 1, width: 1, height: 1),
  ];

  /// Optional override for how many photos getPhotos returns for [offset].
  int? Function(int offset)? pageLengthOverride;

  /// Optional override for the total getPhotos reports for [offset].
  int? Function(int offset)? pageTotalOverride;

  /// How many photos the Quark says it has still to date (#3356).
  int pendingDates = 0;
  bool folderFilter = false;

  /// The storage device the Quark reports photo i on.
  String Function(int i) serialOf = (_) => 'sd1';

  /// Which listed items are videos (#3428).
  bool Function(int i) videoOf = (_) => false;

  /// The stack id and kind the Quark reports for photo i, null for none
  /// (#4184).
  (String, String)? Function(int i) stackOf = (_) => null;

  /// Paths whose favorite, download, copy or album removal the Quark
  /// refuses (#4154).
  final Set<String> failing = {};

  /// Devices whose trash request the Quark refuses.
  final Set<String> failingDeletes = {};

  /// Whether the Quark refuses a selection zip (#4195).
  bool failZips = false;

  /// Answers Apply preset with a refusal.
  bool failApply = false;

  /// The adjustments the last apply job carried.
  PhotoAdjustments? applied;

  /// The capture date the Quark reports for an album item's path.
  DateTime? Function(String relPath) albumTakenOf = (_) => null;

  /// The sort/order the last getPhotos and listAlbumItems calls were asked
  /// for, so a test can check the controller passes them through (#2509).
  PhotoSortField? lastPhotosSort;
  PhotoSortOrder? lastPhotosOrder;
  PhotoSortField? lastAlbumItemsSort;
  PhotoSortOrder? lastAlbumItemsOrder;

  /// Holds the album tree back until it completes, when set.
  Future<void>? albumsGate;
  Object? albumsError;
  final Set<String> failingAdds = {};
  final List<String> calls = [];

  /// What a search throws instead of answering, when set (#2059).
  Object? searchError;

  /// Where the next upload says its files landed.
  List<String> landedPaths = const [];

  /// What a visit leaves for the next one, kept to this fake so no test sees
  /// another's photos. [scope] stands for the Quark and account (#1778).
  String scope = 'quark-a';

  /// The disk a launch's caches write to and read from, when set (#1781).
  ListingSnapshotStore? store;
  late final PhotosListCache listCache = PhotosListCache(
    scope: () => scope,
    store: store,
    diskScope: () => scope,
  );
  late final AlbumsCache albumsCache = AlbumsCache(
    scope: () => scope,
    store: store,
    diskScope: () => scope,
  );

  PhotosController controller() => PhotosController(
    isWeb: false,
    listCache: listCache,
    albumsCache: albumsCache,
    activeHost: () => host,
    searchDelay: Duration.zero,
    pendingDatesDelay: Duration.zero,
    // Recorded so a test can see Photos no longer asks the files search
    // (#3523). Matches come back from getPhotos.
    searchFiles: (query, {serials}) async {
      calls.add('search($query)');
      final error = searchError;
      if (error != null) throw error;
      return const <FileNode>[];
    },
    getRecentPhotos:
        ({
          int offset = 0,
          int limit = 50,
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async => wire.PaginatedPhotosResponse(
          photos: const [],
          total: 0,
          offset: offset,
          limit: limit,
        ),
    getPhotos:
        ({
          int offset = 0,
          int limit = 50,
          String? serial,
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async {
          final query = filter.q.trim();
          final narrowed = filterLabel(filter);
          calls.add(
            query.isEmpty
                ? 'getPhotos($offset$narrowed)'
                : 'getPhotos($offset, q: $query$narrowed)',
          );
          lastPhotosSort = sort;
          lastPhotosOrder = order;
          lastPhotosFilter = filter;
          final error = query.isEmpty ? photosError : searchError;
          if (error != null) throw error;
          final ids = [
            for (var i = 0; i < total; i++)
              if (keeps(i, filter) &&
                  (query.isEmpty ||
                      '$i.jpg'.toLowerCase().contains(query.toLowerCase())))
                i,
          ];
          if (query.isNotEmpty) {
            final sign = order == PhotoSortOrder.asc ? 1 : -1;
            ids.sort((a, b) {
              final cmp = switch (sort) {
                PhotoSortField.name => '$a.jpg'.toLowerCase().compareTo(
                  '$b.jpg'.toLowerCase(),
                ),
                PhotoSortField.added => mtimeOf(a).compareTo(mtimeOf(b)),
                PhotoSortField.taken => (takenOf(a) ?? mtimeOf(a)).compareTo(
                  takenOf(b) ?? mtimeOf(b),
                ),
                // The library never sorts by an album's own order.
                PhotoSortField.custom => 0,
              };
              return sign * cmp;
            });
          }
          final start = offset.clamp(0, ids.length);
          final defaultEnd = (start + limit).clamp(start, ids.length);
          final overriddenLength = pageLengthOverride?.call(offset);
          final end = overriddenLength == null
              ? defaultEnd
              : (start + overriddenLength).clamp(start, ids.length);
          final reportedTotal = pageTotalOverride?.call(offset) ?? ids.length;
          return wire.PaginatedPhotosResponse(
            photos: [
              for (final i in ids.sublist(start, end))
                _wirePhoto(
                  i,
                  serial: serialOf(i),
                  mtime: mtimeOf(i),
                  takenAt: takenOf(i),
                  isVideo: videoOf(i),
                  stackId: stackOf(i)?.$1,
                  stackKind: stackOf(i)?.$2,
                ),
            ],
            total: reportedTotal,
            offset: start,
            limit: limit,
            pendingDates: pendingDates,
            folderFilter: folderFilter,
          );
        },
    // The library's months, in listing order, as the Quark counts them
    // (#4494): by the date the sort orders by, in local time.
    getPhotoTimeline:
        ({
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async {
          calls.add('timeline');
          lastTimelineFilter = filter;
          final error = timelineError;
          if (error != null) throw error;
          final months = <({int year, int month, int count})>[];
          var counted = 0;
          for (var i = 0; i < total; i++) {
            if (!keeps(i, filter)) continue;
            counted++;
            final seconds = sort == PhotoSortField.taken
                ? takenOf(i) ?? mtimeOf(i)
                : mtimeOf(i);
            final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
            final last = months.lastOrNull;
            if (last != null &&
                last.year == date.year &&
                last.month == date.month) {
              months.last = (
                year: last.year,
                month: last.month,
                count: last.count + 1,
              );
            } else {
              months.add((year: date.year, month: date.month, count: 1));
            }
          }
          return PhotoTimelineResponse(months: months, total: counted);
        },
    loadDeviceAssets: () async => deviceAssets,
    listFavoriteKeys: () async => {...favorites},
    toggleFavorite: ({required String relPath, String? serial}) async {
      calls.add('toggle($relPath)');
      final error = favoriteError;
      if (error != null) throw error;
      if (failing.contains(relPath)) throw const ApiException(500);
      final key = '$serial:$relPath';
      if (!favorites.remove(key)) favorites.add(key);
      return favorites.contains(key);
    },
    downloadFileBytes: (path, {String? serial, String? fileName}) async {
      calls.add('download($path)');
      if (path.contains('404')) throw const ApiException(404);
      return Uint8List.fromList([1, 2, 3]);
    },
    thumbnailUrl: (path, {String? serial, String? size}) =>
        Uri.parse('https://quark.local/thumb/$serial/$path'),
    listAlbums: ({bool tree = false}) async {
      calls.add('listAlbums');
      await albumsGate;
      final error = albumsError;
      if (error != null) throw error;
      if (!countFiles) return albums;
      return [
        for (final a in albums)
          _album(
            a.id,
            a.name,
            smartType: a.smartType,
            count: albumFiles[a.id]?.length ?? 0,
          ),
      ];
    },
    createAlbum: (name, {int? parentId}) async {
      calls.add('create($name, $parentId)');
      final album = _album(9, name);
      albums = [...albums, album];
      return album;
    },
    renameAlbum: (id, name) async => throw const ApiException(409),
    deleteAlbum: (id) async => calls.add('delete($id)'),
    createCollection: ({String? preset, String name = '', rules}) async {
      calls.add('collection(${preset ?? name})');
      final album = PhotoAlbum(
        id: 20,
        name: preset == null ? name : 'Screenshots',
        smartType: preset,
        rules: rules ?? const CollectionRules(namePatterns: ['Screenshot*']),
        createdAt: DateTime(2024),
        updatedAt: DateTime(2024),
        itemCount: 0,
      );
      albums = [...albums, album];
      return album;
    },
    setCollectionRules: (id, rules) async {
      calls.add('rules($id, ${rules.toJson()})');
      return albums.firstWhere((a) => a.id == id);
    },
    convertCollection: (id) async {
      calls.add('convert($id)');
      return albums.firstWhere((a) => a.id == id);
    },
    listCollectionExclusions: (id) async => [
      const CollectionExclusion(deviceSerial: 'sd1', relPath: 'x.png'),
    ],
    restoreCollectionExclusion: (id, photo) async =>
        calls.add('restore($id, ${photo.id})'),
    setAutoAdd: (id, rule, {bool paused = false}) async {
      calls.add('autoAdd($id, ${rule.toJson()}, paused: $paused)');
      return albums.firstWhere((a) => a.id == id);
    },
    removeAutoAdd: (id) async {
      calls.add('removeAutoAdd($id)');
      return albums.firstWhere((a) => a.id == id);
    },
    addPhotoToAlbum:
        (albumId, {required deviceSerial, required relPath}) async {
          if (failingAdds.contains(relPath)) throw const ApiException(500);
          calls.add('add($albumId, $relPath)');
          // The Quark's add is idempotent, and says whether it added (#3361).
          final files = albumFiles.putIfAbsent(albumId, () => []);
          if (files.contains(relPath)) return false;
          files.add(relPath);
          return true;
        },
    removePhotoFromAlbum:
        (albumId, {required deviceSerial, required relPath}) async {
          calls.add('remove($albumId, $relPath)');
          if (failing.contains(relPath)) throw const ApiException(500);
          albumFiles[albumId]?.remove(relPath);
        },
    setAlbumCover: (albumId, {required deviceSerial, required relPath}) async {
      calls.add('cover($albumId, $relPath)');
      return albums.firstWhere((a) => a.id == albumId);
    },
    reorderAlbum: (albumId, itemIds) async {
      calls.add('order($albumId, $itemIds)');
      if (failReorder) throw const ApiException(500);
      final files = albumFiles[albumId]!;
      albumFiles[albumId] = [for (final id in itemIds) files[id]];
    },
    listAlbumItems:
        (
          albumId, {
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async {
          calls.add('items($albumId${filterLabel(filter)})');
          lastAlbumItemsSort = sort;
          lastAlbumItemsOrder = order;
          lastAlbumItemsFilter = filter;
          final error = albumItemsError;
          if (error != null) throw error;
          // Favorites mirrors the stars, the way the Quark's does (#992).
          final paths = albumId == 3
              ? [for (final key in favorites) key.substring('sd1:'.length)]
              : albumFiles[albumId] ?? const <String>[];
          final filtered = filter.isEmpty
              ? paths
              : [
                  for (final path in paths)
                    if ((!filter.favorites ||
                            favorites.contains('sd1:$path')) &&
                        _matchesQuery(path, filter.q) &&
                        filter.tagIds.every((tag) {
                          final match = RegExp(
                            r'^camera/(\d+)\.jpg$',
                          ).firstMatch(path);
                          final index = match == null
                              ? null
                              : int.tryParse(match.group(1)!);
                          return index != null &&
                              (tagged[tag]?.contains(index) ?? false);
                        }))
                      path,
                ];
          return [
            for (final (i, path) in filtered.indexed)
              PhotoAlbumItem(
                id: i,
                albumId: albumId,
                deviceSerial: 'sd1',
                relPath: path,
                // A path under auto/ is one an auto-add rule put in (#3568).
                autoAdded: path.startsWith('auto/'),
                addedAt: DateTime(2024),
                takenAt: albumTakenOf(path),
              ),
          ];
        },
    listDevices: () async => devices,
    uploadFiles:
        (
          path,
          files, {
          String? serial,
          bool overwrite = false,
          bool keepBoth = false,
        }) async {
          calls.add('upload(${files.length}, $serial, keepBoth: $keepBoth)');
          return landedPaths;
        },
    saveFile: (filePath, {serial, fileName, strip}) async {
      calls.add('save($filePath, $serial, $fileName)');
      strips.add(strip);
      if (failing.contains(filePath)) throw const ApiException(500);
      return (savedAt: '/saved/$fileName', locationKept: keepsLocation);
    },
    saveSelectionZip: (paths) async {
      calls.add(
        'zip(${paths.map((p) => '${p.serial}:${p.filePath}').join(',')})',
      );
      if (failZips) throw const ApiException(503);
      return null;
    },
    copyPhoto: (relPath, {serial}) async {
      calls.add('copy($relPath, $serial)');
      if (failing.contains(relPath)) throw const ApiException(500);
      return 'camera/1 (copy).jpg';
    },
    applyAdjustments:
        (adjustments, photos, {asCopies = false, presetName}) async {
          applied = adjustments;
          calls.add(
            'apply(${presetName ?? 'pasted'}, '
            '${[for (final p in photos) '${p.serial}:${p.relPath}'].join(' ')}, '
            '$asCopies)',
          );
          if (failApply) throw const ApiException(403);
          return 7;
        },
    deleteFile: (rootDir, fileName, {deviceSerial}) async {
      calls.add('delete($rootDir, $fileName, $deviceSerial)');
      if (removeOnDelete) {
        final relPath = rootDir.isEmpty ? fileName : '$rootDir/$fileName';
        hidden.add('${deviceSerial ?? ''}:$relPath');
      }
    },
    deleteFiles: (paths, {rootDir, deviceSerial}) async {
      calls.add('deleteFiles(${paths.join(',')}, $deviceSerial)');
      if (failingDeletes.contains(deviceSerial)) {
        throw const ApiException(500);
      }
      if (removeOnDelete) {
        for (final relPath in paths) {
          hidden.add('${deviceSerial ?? ''}:$relPath');
        }
      }
    },
    markPhotos: (mark, {required marked, required photos}) async {
      calls.add('mark(${mark.name}, ${photos.length})');
      for (final photo in photos) {
        final key = '${photo.serial}:${photo.relPath}';
        if (marked) {
          hidden.add(key);
        } else {
          hidden.remove(key);
        }
      }
    },
    purgePhotos: (_) async {},
    bytesCache: PhotoBytesCache.instance,
  );
}

void main() {
  setUp(() {
    PhotoBytesCache.instance.clear();
    AppSettings.instance.clearApps();
    // AppSettings is a singleton; a sort choice from one test must not leak
    // into the next controller's initial state (#2509).
    AppSettings.instance.photoSortField.value = PhotoSortField.added;
    AppSettings.instance.photoSortOrder.value = PhotoSortOrder.desc;
    AppSettings.instance.albumSort.value = AlbumSort.nameAsc;
    AppSettings.instance.stackPhotos.value = true;
    AppSettings.instance.unstackedPhotoStacks.value = const {};
    AppSettings.instance.photoStackPicks.value = const {};
    AppSettings.instance.customOrderAlbums.value = const {};
  });

  tearDown(AppSettings.instance.clearApps);

  group('album cover and custom order (#4194)', () {
    List<String> ids(PhotosController c) => [for (final p in c.photos) p.id];

    test('makes a photo the cover and reloads the tree', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);
      quark.calls.clear();

      await controller.makeCover('sd1:camera/1.jpg');

      expect(quark.calls, ['cover(1, camera/1.jpg)', 'listAlbums']);
    });

    test('only an ordinary album can be arranged', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();

      await controller.showAlbum(1);
      expect(controller.canArrange, isTrue);
      await controller.showAlbum(3);
      expect(controller.canArrange, isFalse);
      await controller.showCustomOrder();
      expect(controller.customOrder, isFalse);
    });

    test(
      'Custom asks for the album in its order, with no month headers',
      () async {
        final quark = _FakeQuark()
          ..albumFiles = {
            1: ['camera/1.jpg', 'camera/2.jpg'],
          };
        final controller = quark.controller();
        await controller.refresh();
        await controller.showAlbum(1);
        expect(controller.photoSections, isNotNull);

        await controller.showCustomOrder();

        expect(controller.customOrder, isTrue);
        expect(quark.lastAlbumItemsSort, PhotoSortField.custom);
        expect(controller.photoSections, isNull);
        expect(controller.showsTimeline, isFalse);
        // The library's own sort is untouched.
        expect(controller.sortField, PhotoSortField.added);
      },
    );

    test('another sort leaves Custom, and Custom comes back', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);
      await controller.showCustomOrder();

      // The same field and order the grid already had still leaves Custom.
      await controller.setSort(PhotoSortField.added, PhotoSortOrder.desc);
      expect(controller.customOrder, isFalse);
      expect(quark.lastAlbumItemsSort, PhotoSortField.added);

      await controller.setSort(PhotoSortField.taken, PhotoSortOrder.desc);
      expect(quark.lastAlbumItemsSort, PhotoSortField.taken);

      await controller.showCustomOrder();
      expect(quark.lastAlbumItemsSort, PhotoSortField.custom);
    });

    test('Custom is the album\'s alone', () async {
      final quark = _FakeQuark()
        ..albums = [_album(1, 'Trips'), _album(4, 'Beach')]
        ..albumFiles = {
          1: ['camera/1.jpg'],
          4: ['camera/2.jpg'],
        };
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);
      await controller.showCustomOrder();

      await controller.showAlbum(4);
      expect(controller.customOrder, isFalse);
      expect(quark.lastAlbumItemsSort, PhotoSortField.added);
      await controller.showAlbum(null);
      expect(controller.customOrder, isFalse);
      expect(quark.lastPhotosSort, PhotoSortField.added);
    });

    test('moving a photo shows at once and saves the order', () async {
      final quark = _FakeQuark()
        ..albumFiles = {
          1: ['camera/1.jpg', 'camera/2.jpg', 'camera/3.jpg'],
        };
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);
      await controller.showCustomOrder();
      quark.calls.clear();

      await controller.movePhoto('sd1:camera/3.jpg', 'sd1:camera/1.jpg');

      expect(ids(controller), [
        'sd1:camera/3.jpg',
        'sd1:camera/1.jpg',
        'sd1:camera/2.jpg',
      ]);
      expect(quark.calls, ['order(1, [2, 0, 1])']);
    });

    test('a move the Quark refuses goes back', () async {
      final quark = _FakeQuark()
        ..albumFiles = {
          1: ['camera/1.jpg', 'camera/2.jpg'],
        }
        ..failReorder = true;
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);
      await controller.showCustomOrder();

      await expectLater(
        controller.movePhoto('sd1:camera/2.jpg', 'sd1:camera/1.jpg'),
        throwsA(isA<ApiException>()),
      );

      expect(ids(controller), ['sd1:camera/1.jpg', 'sd1:camera/2.jpg']);
    });

    test('outside Custom a move does nothing', () async {
      final quark = _FakeQuark()
        ..albumFiles = {
          1: ['camera/1.jpg', 'camera/2.jpg'],
        };
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);
      quark.calls.clear();

      await controller.movePhoto('sd1:camera/2.jpg', 'sd1:camera/1.jpg');

      expect(quark.calls, isEmpty);
    });
  });

  group('refresh', () {
    test('loads the first page, device photos, favorites and albums', () async {
      final quark = _FakeQuark(total: 60)..favorites = {'sd1:camera/1.jpg'};
      final controller = quark.controller();
      var notified = 0;
      controller.addListener(() => notified++);

      await controller.refresh();

      // The whole library is laid out, and what has not loaded is a
      // placeholder (#4494).
      expect(controller.photos, hasLength(60));
      expect(
        controller.photos.where((p) => p.isPlaceholder),
        hasLength(60 - PhotosController.pageSize),
      );
      expect(controller.photos.first.hasLiveVideo, isTrue);
      expect(controller.photos[1].isFavorite, isTrue);
      expect(controller.photos[2].projection, PanoramaKind.sphere);
      expect(controller.photos[1].projection, isNull);
      expect(controller.hasMore, isFalse);
      expect(controller.albumsLoading, isFalse);
      expect(
        {for (final c in controller.categories) c.id: c.count},
        {'all': 61, 'quark': 60, 'mobile': 1, 'favorites': 1},
      );
      expect(notified, greaterThan(0));
    });

    test('keeps the grid until the new lists arrive', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();

      final pending = controller.refresh();
      expect(controller.photos, hasLength(3));
      await pending;
      expect(controller.photos, hasLength(3));
    });

    test('asks the Quark nothing when no host is chosen', () async {
      final quark = _FakeQuark()..host = null;
      final controller = quark.controller();

      await controller.refresh();

      expect(quark.calls.where((c) => c.startsWith('getPhotos')), isEmpty);
      expect(controller.quarkUnreachable, isFalse);
      expect(controller.photos, isEmpty);
    });

    test('flags an unreachable Quark rather than an empty library', () async {
      final quark = _FakeQuark()
        ..photosError = http.ClientException('connection refused');
      final controller = quark.controller();

      await controller.refresh();

      expect(controller.photos, isEmpty);
      expect(controller.quarkUnreachable, isTrue);
    });

    test('an answered failure is not "unreachable"', () async {
      final quark = _FakeQuark()..photosError = const ApiException(500);
      final controller = quark.controller();

      await controller.refresh();

      expect(controller.quarkUnreachable, isFalse);
    });
  });

  group('cold launch (#1781)', () {
    test('the grid, favorites and albums show from disk before the Quark '
        'answers, then refresh', () async {
      final disk = MemoryListingSnapshotStore();
      final first = _FakeQuark(total: 60)
        ..store = disk
        ..favorites = {'sd1:camera/1.jpg'};
      await first.controller().refresh();
      await pumpEventQueue();

      // The next launch: fresh caches over the same disk, and a Quark that
      // has not answered yet.
      final gate = Completer<void>();
      final relaunched = _FakeQuark(total: 61)
        ..store = disk
        ..albumsGate = gate.future;
      final controller = relaunched.controller();
      expect(controller.photos, isEmpty);
      await pumpEventQueue();

      expect(relaunched.calls, isEmpty);
      expect(
        controller.photos.where((p) => !p.isPlaceholder),
        hasLength(PhotosController.pageSize),
      );
      expect(controller.photos[1].isFavorite, isTrue);
      expect(controller.albums, isNotEmpty);

      final refreshing = controller.refresh();
      gate.complete();
      await refreshing;
      expect(controller.photos, hasLength(61));
    });

    test('a snapshot read after the Quark answered does not replace the '
        'answer', () async {
      final disk = MemoryListingSnapshotStore();
      final first = _FakeQuark(total: 3)..store = disk;
      await first.controller().refresh();
      await pumpEventQueue();

      final relaunched = _FakeQuark(total: 2)..store = disk;
      final controller = relaunched.controller();
      await controller.refresh();
      await pumpEventQueue();

      expect(controller.photos, hasLength(2));
    });
  });

  group('session cache (#1778)', () {
    test('a return visit shows the last first page before any fetch', () async {
      final quark = _FakeQuark(total: 60)..favorites = {'sd1:camera/1.jpg'};
      await quark.controller().refresh();
      quark.calls.clear();

      final returning = quark.controller();

      expect(quark.calls, isEmpty);
      expect(returning.photos, hasLength(60));
      expect(
        returning.photos.where((p) => !p.isPlaceholder),
        hasLength(PhotosController.pageSize),
      );
      expect(returning.photos[1].isFavorite, isTrue);
      expect(
        {for (final c in returning.categories) c.id: c.count}['quark'],
        60,
      );
    });

    test('the refresh behind a return visit replaces what was kept', () async {
      final quark = _FakeQuark();
      await quark.controller().refresh();
      quark.total = 2;

      final returning = quark.controller();
      expect(returning.photos, hasLength(3));
      await returning.refresh();

      expect(returning.photos, hasLength(2));
      expect(quark.controller().photos, hasLength(2));
    });

    test(
      'a failed refresh keeps the photos on screen and in the cache',
      () async {
        final quark = _FakeQuark();
        final controller = quark.controller();
        await controller.refresh();
        quark.photosError = http.ClientException('connection refused');

        await controller.refresh();

        expect(controller.photos, hasLength(3));
        expect(quark.controller().photos, hasLength(3));
      },
    );

    test('a failed refresh into another sort does not keep the old '
        'order', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      quark.photosError = http.ClientException('connection refused');

      await controller.setSort(PhotoSortField.name, PhotoSortOrder.asc);

      expect(controller.photos, isEmpty);
      expect(controller.quarkUnreachable, isTrue);
    });

    test('a toggled favorite is there on the return visit', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();

      await controller.toggleFavorite('sd1:camera/1.jpg');
      expect(quark.controller().photos[1].isFavorite, isTrue);

      await controller.toggleFavorite('sd1:camera/1.jpg');
      expect(quark.controller().photos[1].isFavorite, isFalse);
    });

    test('a deleted photo is gone on the return visit', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      quark.total = 2;

      await controller.deletePhoto('sd1:camera/2.jpg');

      expect(quark.controller().photos, hasLength(2));
    });

    test('an answer for the Quark that was left is not kept for the new '
        'one', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      final pending = controller.refresh();
      quark.scope = 'quark-b';
      await pending;

      expect(quark.controller().photos, isEmpty);
    });

    test('photos kept in one sort are not shown under another', () async {
      final quark = _FakeQuark();
      await quark.controller().refresh();
      AppSettings.instance.photoSortOrder.value = PhotoSortOrder.asc;

      expect(quark.controller().photos, isEmpty);
    });

    test('nothing is shown when no host is chosen', () async {
      final quark = _FakeQuark();
      await quark.controller().refresh();
      quark.host = null;

      expect(quark.controller().photos, isEmpty);
    });

    test('Demo mode neither reads nor fills the shared cache', () async {
      PhotosListCache.instance.putPhotos(
        [_wirePhoto(7)],
        total: 1,
        sort: PhotoSortField.added,
        order: PhotoSortOrder.desc,
      );
      addTearDown(PhotosListCache.instance.clear);

      final demo = PhotosController.demo();
      expect(demo.photos, isEmpty);
      await demo.refresh();

      expect(demo.photos, isNotEmpty);
      expect(
        PhotosListCache.instance
            .photos(sort: PhotoSortField.added, order: PhotoSortOrder.desc)!
            .photos
            .single
            .fileName,
        '7.jpg',
      );
    });
  });

  group('album session cache (#1779)', () {
    test('a return visit shows the album tree before any fetch', () async {
      final quark = _FakeQuark();
      await quark.controller().refresh();
      quark.calls.clear();

      final returning = quark.controller();

      expect(quark.calls, isEmpty);
      expect(returning.albumsLoading, isFalse);
      expect(returning.albums.map((a) => a.name), [
        'Favorites',
        'Inbox',
        'Trips',
      ]);
    });

    test('a return visit to an album shows its items before any '
        'fetch', () async {
      final quark = _FakeQuark();
      final first = quark.controller();
      await first.refresh();
      await first.showAlbum(1);
      quark.calls.clear();

      final returning = quark.controller();
      final showing = returning.showAlbumLink('Trips');

      expect(returning.selectedAlbumId, 1);
      expect(returning.albumLoading, isFalse);
      expect(returning.photos.map((p) => p.id), ['sd1:camera/1.jpg']);
      await showing;
    });

    test('reopening an album shows its items before the fetch', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);
      await controller.showAlbum(null);

      final showing = controller.showAlbum(1);

      expect(controller.albumLoading, isFalse);
      expect(controller.photos.map((p) => p.id), ['sd1:camera/1.jpg']);
      await showing;
    });

    test('the fetch behind a kept album replaces what was kept', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);
      await controller.showAlbum(null);
      quark.albumFiles[1] = ['camera/1.jpg', 'camera/2.jpg'];
      quark.albums = [_album(1, 'Voyages'), ...quark.albums.skip(1)];

      await controller.showAlbum(1);
      expect(controller.photos, hasLength(2));

      final returning = quark.controller();
      expect(returning.albums.last.name, 'Trips');
      await returning.refresh();
      expect(returning.albums.last.name, 'Voyages');
      expect(quark.controller().albums.last.name, 'Voyages');
    });

    test(
      'a failed refresh keeps the album on screen and in the cache',
      () async {
        final quark = _FakeQuark();
        final controller = quark.controller();
        await controller.refresh();
        await controller.showAlbum(1);
        quark.albumItemsError = http.ClientException('connection refused');
        quark.albumsError = http.ClientException('connection refused');

        await controller.refresh();

        expect(controller.albums, hasLength(3));
        expect(controller.albumError, isNull);
        expect(controller.photos.map((p) => p.id), ['sd1:camera/1.jpg']);

        final returning = quark.controller();
        final showing = returning.showAlbumLink('Trips');
        expect(returning.photos.map((p) => p.id), ['sd1:camera/1.jpg']);
        await showing;
        expect(returning.photos.map((p) => p.id), ['sd1:camera/1.jpg']);
      },
    );

    test('a failed refresh into another sort does not keep the old '
        'order', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);
      quark.albumItemsError = const ApiException(500);

      await controller.setSort(PhotoSortField.name, PhotoSortOrder.asc);

      expect(controller.photos, isEmpty);
      expect(controller.albumError, isA<ApiException>());
    });

    test('items kept in one sort are not shown under another', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);
      await controller.showAlbum(null);
      AppSettings.instance.photoSortOrder.value = PhotoSortOrder.asc;

      final returning = quark.controller();
      final showing = returning.showAlbumLink('Trips');

      expect(returning.albumLoading, isTrue);
      await showing;
    });

    test('a link the kept tree cannot name waits for the fresh '
        'tree', () async {
      final quark = _FakeQuark();
      await quark.controller().refresh();
      quark.albums = [...quark.albums, _album(4, 'Hikes')];
      quark.albumFiles[4] = ['camera/2.jpg'];

      final returning = quark.controller();
      await returning.showAlbumLink('Hikes');
      expect(returning.albumLink, 'Hikes', reason: 'the URL keeps the link');

      await returning.refresh();

      expect(returning.selectedAlbumId, 4);
      expect(returning.photos.map((p) => p.id), ['sd1:camera/2.jpg']);

      await returning.showAlbumLink('Nowhere');
      expect(returning.albumLink, isNull, reason: 'the fresh tree has spoken');
    });

    test('deleting a photo forgets the items of every album', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);
      await controller.showAlbum(null);

      await controller.deletePhoto('sd1:camera/1.jpg');

      expect(
        quark.albumsCache.items(
          1,
          sort: PhotoSortField.added,
          order: PhotoSortOrder.desc,
        ),
        isNull,
      );
    });

    test('a toggled favorite forgets the Favorites album\'s items', () async {
      final quark = _FakeQuark()..favorites = {'sd1:camera/0.jpg'};
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(3);
      await controller.showAlbum(1);

      await controller.toggleFavorite('sd1:camera/1.jpg');
      final showing = controller.showAlbum(3);

      expect(controller.albumLoading, isTrue);
      await showing;
      expect(controller.photos, hasLength(2));
      expect(
        quark.albumsCache.items(
          1,
          sort: PhotoSortField.added,
          order: PhotoSortOrder.desc,
        ),
        isNotNull,
      );
    });

    test('another Quark never shows this one\'s albums', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);

      quark.scope = 'quark-b';

      final other = quark.controller();
      expect(other.albums, isEmpty);
      expect(other.albumsLoading, isTrue);
      expect(
        quark.albumsCache.items(
          1,
          sort: PhotoSortField.added,
          order: PhotoSortOrder.desc,
        ),
        isNull,
      );
    });

    test('an answer for the Quark that was left is not kept for the new '
        'one', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      final pending = controller.refresh();
      quark.scope = 'quark-b';
      await pending;

      expect(quark.controller().albums, isEmpty);
    });

    test('no album tree is shown when no host is chosen', () async {
      final quark = _FakeQuark();
      await quark.controller().refresh();
      quark.host = null;

      expect(quark.controller().albums, isEmpty);
    });

    test('Demo mode neither reads nor fills the shared cache', () async {
      AlbumsCache.instance.putAlbums([_album(77, 'Kept')]);
      addTearDown(AlbumsCache.instance.clear);

      final demo = PhotosController.demo();
      expect(demo.albums, isEmpty);
      await demo.refresh();

      expect(demo.albums, isNotEmpty);
      expect(AlbumsCache.instance.albums!.single.name, 'Kept');
    });
  });

  group('paging (#4494)', () {
    Iterable<String> pages(_FakeQuark quark) =>
        quark.calls.where((c) => c.startsWith('getPhotos'));
    int placeholders(PhotosController c) =>
        c.photos.where((p) => p.isPlaceholder).length;

    test('lays the library out whole and loads a page when one of its '
        'slots is shown', () async {
      final quark = _FakeQuark(total: 70);
      final controller = quark.controller();
      await controller.refresh();

      expect(controller.photos, hasLength(70));
      expect(placeholders(controller), 20);
      expect(controller.hasMore, isFalse);

      controller.loadTile(60);
      controller.loadTile(61);
      await pumpEventQueue();

      expect(placeholders(controller), 0);
      expect(controller.photos[60].name, '60.jpg');
      expect(pages(quark), ['getPhotos(0)', 'getPhotos(50)']);

      // A loaded page is never asked for again, nor is a photo's tile.
      controller.loadTile(60);
      controller.loadTile(0);
      await pumpEventQueue();
      expect(pages(quark), hasLength(2));
    });

    test('a jump loads only the page it lands on, not those between '
        '(#4494)', () async {
      final quark = _FakeQuark(total: 20000);
      final controller = quark.controller();
      await controller.refresh();

      controller.loadTile(controller.tileOfPhoto(15123));
      await pumpEventQueue();

      expect(pages(quark), ['getPhotos(0)', 'getPhotos(15100)']);
      expect(controller.photos[15123].name, '15123.jpg');
      expect(placeholders(controller), 20000 - 100);
    });

    test('a scrubber drag loads nothing until it lets go', () async {
      final quark = _FakeQuark(total: 400);
      final controller = quark.controller();
      await controller.refresh();

      controller.beginScrub();
      controller.loadTile(200);
      controller.loadTile(300);
      await pumpEventQueue();
      expect(pages(quark), ['getPhotos(0)']);

      controller.endScrub();
      controller.loadTile(300);
      await pumpEventQueue();
      expect(pages(quark), ['getPhotos(0)', 'getPhotos(300)']);
    });

    test('the viewer stepping onto a slot not loaded loads its page', () async {
      final quark = _FakeQuark(total: 120);
      final controller = quark.controller();
      await controller.refresh();

      final (_, name, _, _) = await controller.loadPhotoAt(110);
      expect(name, '110.jpg');
      expect(pages(quark), ['getPhotos(0)', 'getPhotos(100)']);
    });

    // #3357: the viewer counted the page loaded, "41 / 50" of 364.
    test('the total counts pages not loaded yet, per view', () async {
      final quark = _FakeQuark(total: 364);
      final controller = quark.controller();
      await controller.refresh();
      // Every slot is a tile, loaded or not (#4494).
      expect(controller.photoCount, 364);

      // Quark is the default category; the fake has one device photo.
      expect(controller.photoTotal, 364);
      controller.selectCategory(PhotoCategory.all);
      expect(controller.photoTotal, 365);
      controller.selectCategory(PhotoCategory.mobile);
      expect(controller.photoTotal, 1);
      await controller.selectCategory(PhotoCategory.favorites);
      expect(controller.photoTotal, controller.photoCount);

      // A search that has not answered yet, and an album, count what is
      // showing. Once the matches arrive they page with the library.
      await controller.selectCategory(PhotoCategory.quark);
      controller.setSearchQuery('7');
      expect(controller.photoTotal, controller.photoCount);
      controller.setSearchQuery('');
      await controller.showAlbum(1);
      expect(controller.photoTotal, controller.photoCount);
      await controller.showAlbum(null);
      expect(controller.photoTotal, 364);
    });

    test('the total holds while the Quark organizes dates (#3356)', () async {
      AppSettings.instance.photoSortField.value = PhotoSortField.taken;
      final quark = _FakeQuark(total: 364)..pendingDates = 364;
      final controller = quark.controller();
      addTearDown(controller.dispose);
      await controller.refresh();

      expect(controller.isOrganizingDates, isTrue);
      expect(controller.photoTotal, 364);
    });

    test('waits for the first page before paging', () async {
      final quark = _FakeQuark(total: 70);
      final controller = quark.controller();

      await controller.loadMoreQuarkPhotos();

      expect(quark.calls, isEmpty);
    });

    test('drops a page that lands after a refresh', () async {
      final quark = _FakeQuark(total: 70);
      final controller = quark.controller();
      await controller.refresh();

      controller.loadTile(60);
      await controller.refresh();
      await pumpEventQueue();

      expect(placeholders(controller), 20);
    });

    test('a refresh keeps the pages already scrolled through, so scrolling '
        'asks for each page once (#3365)', () async {
      final quark = _FakeQuark(total: 364);
      final controller = quark.controller();
      await controller.refresh();
      controller.loadTile(60);
      await pumpEventQueue();

      await controller.refresh();
      expect(placeholders(controller), 364 - 100);
      controller.loadTile(120);
      await pumpEventQueue();

      expect(placeholders(controller), 364 - 150);
      expect(pages(quark), [
        'getPhotos(0)',
        'getPhotos(50)',
        'getPhotos(0)',
        'getPhotos(100)',
      ]);
    });

    test('a refresh past the most one listing returns asks in steps '
        '(#3365)', () async {
      final quark = _FakeQuark(total: 364);
      final controller = quark.controller();
      await controller.refresh();
      for (var page = 1; page <= 4; page++) {
        controller.loadTile(page * PhotosController.pageSize);
      }
      // And one apart from the rest, which is asked for on its own.
      controller.loadTile(320);
      await pumpEventQueue();
      quark.calls.clear();

      await controller.refresh();

      expect(placeholders(controller), 364 - 300);
      expect(pages(quark), [
        'getPhotos(0)',
        'getPhotos(200)',
        'getPhotos(300)',
      ]);
    });
  });

  group('videos (#3428)', () {
    Future<(_FakeQuark, PhotosController, int)> loaded() async {
      final quark = _FakeQuark()..videoOf = (i) => i == 1;
      final controller = quark.controller();
      await controller.refresh();
      quark.calls.clear();
      final index = controller.photos.indexWhere((p) => p.id.endsWith('.mp4'));
      return (quark, controller, index);
    }

    test('a listed video is a video tile with its length', () async {
      final (_, controller, index) = await loaded();

      final video = controller.photos[index];
      expect(video.isVideo, isTrue);
      expect(video.duration, const Duration(seconds: 42));
      expect(controller.photos.where((p) => p.isVideo), hasLength(1));
    });

    test('opening, loading or prefetching a video downloads nothing', () async {
      final (quark, controller, index) = await loaded();

      expect(await controller.openPhotoAt(index), isNull);
      final (bytes, _, _, _) = await controller.loadPhotoAt(index);
      expect(bytes, isNull);
      await controller.prefetchPhotoAt(index);

      expect(quark.calls.where((c) => c.startsWith('download')), isEmpty);
    });

    test('names where a video streams from, and nothing for a photo', () async {
      final (_, controller, index) = await loaded();

      final video = controller.videoAt(index);
      expect(video?.name, '1.mp4');
      expect(video?.url.queryParameters['filePath'], 'camera/1.mp4');
      expect(video?.url.queryParameters['serial'], 'sd1');
      expect(controller.videoAt(index == 0 ? 1 : 0), isNull);
    });
  });

  group('stacks (#4184)', () {
    // 0 alone, 1-3 a burst, 4 and 5 a RAW+JPEG pair, as the Quark sends
    // them: together, the pick first.
    Future<PhotosController> loaded() async {
      final quark = _FakeQuark(total: 6)
        ..stackOf = (i) => switch (i) {
          1 || 2 || 3 => ('sd1:camera/1.jpg', 'burst'),
          4 || 5 => ('sd1:camera/4.jpg', 'raw'),
          _ => null,
        };
      final controller = quark.controller();
      await controller.refresh();
      return controller;
    }

    List<String> names(PhotosController c) => [
      for (final p in c.photos) p.name,
    ];

    test('folds each stack into one tile showing its pick, counted', () async {
      final controller = await loaded();

      expect(names(controller), ['0.jpg', '1.jpg', '4.jpg']);
      expect(controller.photoCount, 3);
      final burst = controller.photos[1];
      expect(burst.stackCount, 3);
      expect(burst.stackKind, PhotoStackKind.burst);
      expect(burst.stackExpanded, isFalse);
      expect(controller.photos[2].stackKind, PhotoStackKind.raw);
      expect(controller.photos[0].isStack, isFalse);
      // The counts count photos, not tiles.
      final quark = controller.categories.firstWhere((c) => c.id == 'quark');
      expect(quark.count, 6);
      // The month header covers the three tiles the grid draws.
      expect(controller.photoSections?.single.count, 3);
    });

    test('the viewer steps through tiles', () async {
      final controller = await loaded();

      final (_, name, _, _) = await controller.loadPhotoAt(2);
      expect(name, '4.jpg');
    });

    test('opens and folds a stack from any of its tiles', () async {
      final controller = await loaded();
      final burstId = controller.photos[1].id;

      controller.toggleStack(burstId);
      expect(names(controller), ['0.jpg', '1.jpg', '2.jpg', '3.jpg', '4.jpg']);
      expect(controller.photos[2].stackExpanded, isTrue);
      expect(controller.photos[2].stackCount, 3);

      controller.toggleStack(controller.photos[3].id);
      expect(names(controller), ['0.jpg', '1.jpg', '4.jpg']);
    });

    test('a chosen pick shows on the folded tile', () async {
      final controller = await loaded();
      controller.toggleStack(controller.photos[1].id);
      final third = controller.photos[3].id;
      expect(controller.stackOf(third)?.isPick, isFalse);

      await controller.choosePick(third);

      expect(names(controller), ['0.jpg', '3.jpg', '4.jpg']);
      expect(controller.stackOf(third), (
        count: 3,
        expanded: false,
        isPick: true,
      ));
    });

    test('unstacking shows the photos separately', () async {
      final controller = await loaded();

      await controller.unstack(controller.photos[2].id);

      expect(names(controller), ['0.jpg', '1.jpg', '4.jpg', '5.jpg']);
      expect(controller.stackOf(controller.photos[2].id), isNull);
    });

    test('with stacking off every photo is its own tile', () async {
      final controller = await loaded();

      await controller.setStacking(false);

      expect(controller.photoCount, 6);
      expect(controller.photos.where((p) => p.isStack), isEmpty);
      expect(AppSettings.instance.stackPhotos.value, isFalse);
    });

    test('selecting all in a stack selects its folded photos too', () async {
      final controller = await loaded();

      controller.selectAllInStack(controller.photos[1].id);

      expect(controller.selectionMode, isTrue);
      expect(controller.selectedIds, {
        'sd1:camera/1.jpg',
        'sd1:camera/2.jpg',
        'sd1:camera/3.jpg',
      });
    });
  });

  group('one Quark photo (#2276)', () {
    Future<(_FakeQuark, PhotosController)> loaded() async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      quark.calls.clear();
      return (quark, controller);
    }

    test('downloads it by path, serial and name', () async {
      final (quark, controller) = await loaded();

      await controller.downloadPhoto('sd1:camera/1.jpg');

      expect(quark.calls, ['save(camera/1.jpg, sd1, 1.jpg)']);
    });

    test('downloads photo without files grant (#4119)', () async {
      AppSettings.instance.setApps([AppId.photos]);
      final (quark, controller) = await loaded();

      final result = await controller.downloadPhoto('sd1:camera/1.jpg');

      expect(result, (name: '1.jpg', locationKept: false));
      expect(quark.calls, ['save(camera/1.jpg, sd1, 1.jpg)']);
    });

    test('passes one download its location choice, and reports a kept '
        'location (#4496)', () async {
      final (quark, controller) = await loaded();
      const keep = DownloadStrip(location: false, camera: false);

      final plain = await controller.downloadPhoto('sd1:camera/1.jpg');
      quark.keepsLocation = true;
      final flipped = await controller.downloadPhoto(
        'sd1:camera/1.jpg',
        strip: keep,
      );

      expect(quark.strips, [null, keep]);
      expect(plain, (name: '1.jpg', locationKept: false));
      expect(flipped, (name: '1.jpg', locationKept: true));
    });

    test('copies it, reloads, and names the copy', () async {
      final (quark, controller) = await loaded();

      final name = await controller.copyPhoto('sd1:camera/1.jpg');

      expect(name, '1 (copy).jpg');
      expect(quark.calls.first, 'copy(camera/1.jpg, sd1)');
      expect(quark.calls, contains('getPhotos(0)'));
    });

    test('hands over its bytes for the clipboard (#3436)', () async {
      final (quark, controller) = await loaded();

      final bytes = await controller.photoBytes('sd1:camera/1.jpg');

      expect(bytes, [1, 2, 3]);
      expect(quark.calls, ['download(camera/1.jpg)']);
    });

    test('deletes it from its folder and reloads', () async {
      final (quark, controller) = await loaded();

      await controller.deletePhoto('sd1:camera/1.jpg');

      expect(quark.calls.first, 'delete(camera, 1.jpg, sd1)');
      expect(quark.calls, contains('getPhotos(0)'));
    });

    test('leaves a device photo alone', () async {
      final (quark, controller) = await loaded();

      await controller.downloadPhoto('asset:dev1');
      expect(await controller.copyPhoto('asset:dev1'), isNull);
      expect(await controller.photoBytes('asset:dev1'), isNull);
      await controller.deletePhoto('asset:dev1');

      expect(quark.calls, isEmpty);
    });
  });

  group('acting on a selection (#4154)', () {
    Future<(_FakeQuark, PhotosController)> selecting({
      int total = 3,
      Set<String> favorites = const {},
    }) async {
      final quark = _FakeQuark(total: total)..favorites = {...favorites};
      final controller = quark.controller();
      await controller.refresh();
      controller.enterSelectionMode();
      quark.calls.clear();
      return (quark, controller);
    }

    void selectQuarkPhotos(PhotosController controller) {
      for (final photo in controller.photos) {
        if (photo.isRemote) controller.toggleSelection(photo.id);
      }
    }

    int count(_FakeQuark quark, String prefix) =>
        quark.calls.where((call) => call.startsWith(prefix)).length;

    test('favorites all 50 and reloads once', () async {
      final (quark, controller) = await selecting(total: 50);
      selectQuarkPhotos(controller);
      quark.calls.clear();
      expect(controller.selectedIds, hasLength(50));
      expect(controller.selectionAllFavorites, isFalse);

      final outcome = await controller.favoriteSelected();

      expect((outcome.done, outcome.failed), (50, 0));
      expect(count(quark, 'toggle('), 50);
      expect(count(quark, 'listAlbums'), 1);
      expect(count(quark, 'getPhotos'), 0);
      expect(
        controller.photos.where((p) => p.isRemote).every((p) => p.isFavorite),
        isTrue,
      );
      expect(controller.selectionMode, isFalse);
    });

    test('favorites only the photos that are not yet favorites', () async {
      final (quark, controller) = await selecting(
        favorites: {'sd1:camera/1.jpg'},
      );
      selectQuarkPhotos(controller);

      await controller.favoriteSelected();

      expect(
        quark.calls.where((call) => call.startsWith('toggle(')),
        unorderedEquals(['toggle(camera/0.jpg)', 'toggle(camera/2.jpg)']),
      );
      expect(
        controller.photos.where((p) => p.isRemote && p.isFavorite),
        hasLength(3),
      );
    });

    test(
      'a selection of favorites reads Unfavorite and takes them all out',
      () async {
        final (quark, controller) = await selecting(
          favorites: {
            'sd1:camera/0.jpg',
            'sd1:camera/1.jpg',
            'sd1:camera/2.jpg',
          },
        );
        selectQuarkPhotos(controller);
        expect(controller.selectionAllFavorites, isTrue);

        await controller.favoriteSelected();

        expect(count(quark, 'toggle('), 3);
        expect(quark.favorites, isEmpty);
        expect(controller.photos.any((p) => p.isFavorite), isFalse);
      },
    );

    test('a partial failure keeps only the failed photos selected', () async {
      final (quark, controller) = await selecting();
      quark.failing.add('camera/1.jpg');
      selectQuarkPhotos(controller);

      final outcome = await controller.favoriteSelected();

      expect((outcome.done, outcome.failed), (2, 1));
      expect(outcome.error, isA<ApiException>());
      expect(controller.selectionMode, isTrue);
      expect(controller.selectedIds, {'sd1:camera/1.jpg'});
      expect(count(quark, 'listAlbums'), 1);
    });

    test('downloads the selection as one zip (#4195)', () async {
      final quark = _FakeQuark(total: 3)
        ..serialOf = (i) => i == 1 ? 'usb2' : 'sd1';
      final controller = quark.controller();
      await controller.refresh();
      controller.enterSelectionMode();
      selectQuarkPhotos(controller);
      quark.calls.clear();

      final outcome = await controller.downloadSelected();

      expect(outcome.done, 3);
      expect(quark.calls, hasLength(1));
      expect(
        quark.calls.single,
        allOf(
          startsWith('zip('),
          contains('sd1:camera/0.jpg'),
          contains('usb2:camera/1.jpg'),
          contains('sd1:camera/2.jpg'),
        ),
      );
      expect(count(quark, 'save('), 0);
      expect(controller.selectionMode, isFalse);
    });

    test('a refused zip keeps the whole selection', () async {
      final (quark, controller) = await selecting();
      quark.failZips = true;
      selectQuarkPhotos(controller);

      final outcome = await controller.downloadSelected();

      expect((outcome.done, outcome.failed), (0, 3));
      expect(outcome.error, isA<ApiException>());
      expect(controller.selectedIds, hasLength(3));
    });

    test('copies each photo and reloads the library once', () async {
      final (quark, controller) = await selecting();
      selectQuarkPhotos(controller);

      final outcome = await controller.copySelected();

      expect(outcome.done, 3);
      expect(count(quark, 'copy('), 3);
      expect(count(quark, 'getPhotos(0)'), 1);
    });

    test('trashes the selection in one request per device, then reloads '
        'once', () async {
      final quark = _FakeQuark(total: 4)
        ..serialOf = (i) => i.isEven ? 'sd1' : 'usb2';
      final controller = quark.controller();
      await controller.refresh();
      controller.enterSelectionMode();
      selectQuarkPhotos(controller);
      quark.calls.clear();

      final outcome = await controller.deleteSelected();

      expect(outcome.done, 4);
      expect(
        quark.calls.where((call) => call.startsWith('deleteFiles(')),
        unorderedEquals([
          'deleteFiles(camera/0.jpg,camera/2.jpg, sd1)',
          'deleteFiles(camera/1.jpg,camera/3.jpg, usb2)',
        ]),
      );
      expect(count(quark, 'getPhotos(0)'), 1);
      expect(controller.selectionMode, isFalse);
    });

    test('a device the Quark refused keeps its photos selected', () async {
      final quark = _FakeQuark(total: 4)
        ..serialOf = ((i) => i.isEven ? 'sd1' : 'usb2')
        ..failingDeletes.add('usb2');
      final controller = quark.controller();
      await controller.refresh();
      controller.enterSelectionMode();
      selectQuarkPhotos(controller);

      final outcome = await controller.deleteSelected();

      expect((outcome.done, outcome.failed), (2, 2));
      expect(controller.selectedIds, {
        'usb2:camera/1.jpg',
        'usb2:camera/3.jpg',
      });
    });

    test('removes the selection from the album showing only', () async {
      final quark = _FakeQuark()
        ..albumFiles = {
          1: ['camera/0.jpg', 'camera/1.jpg', 'camera/2.jpg'],
          4: ['camera/0.jpg'],
        };
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);
      controller.enterSelectionMode();
      controller
        ..toggleSelection('sd1:camera/0.jpg')
        ..toggleSelection('sd1:camera/1.jpg');
      quark.calls.clear();

      final outcome = await controller.removeSelectedFromAlbum();

      expect(outcome.done, 2);
      expect(
        quark.calls.where((call) => call.startsWith('remove(')),
        unorderedEquals(['remove(1, camera/0.jpg)', 'remove(1, camera/1.jpg)']),
      );
      expect(quark.albumFiles[4], ['camera/0.jpg']);
      expect(controller.photos.map((p) => p.id), ['sd1:camera/2.jpg']);
      expect(count(quark, 'listAlbums'), 1);
      expect(controller.selectionMode, isFalse);
    });

    test('applies a preset to the whole selection as one job', () async {
      final (quark, controller) = await selecting(total: 50);
      selectQuarkPhotos(controller);
      quark.calls.clear();
      const preset = PhotoPreset(
        id: 'warm',
        name: 'Warm',
        adjustments: PhotoAdjustments(),
      );

      final outcome = await controller.applyPresetToSelected(
        preset,
        asCopies: true,
      );

      expect((outcome.done, outcome.failed), (50, 0));
      final applies = quark.calls.where((c) => c.startsWith('apply('));
      expect(applies, hasLength(1));
      expect(
        applies.single,
        allOf(contains('sd1:camera/49.jpg'), endsWith('true)')),
      );
      expect(controller.selectionMode, isFalse);
    });

    test('pastes copied edits onto 50 photos as one job (#4197)', () async {
      final (quark, controller) = await selecting(total: 50);
      selectQuarkPhotos(controller);
      quark.calls.clear();
      final copied = const PhotoAdjustments()
          .withValue(PhotoAdjustment.shadows, 0.3)
          .withLevel(PhotoChannel.rgb, const PhotoLevel(black: 0.1));

      final outcome = await controller.pasteEditsToSelected(
        copied,
        asCopies: false,
      );

      expect((outcome.done, outcome.failed), (50, 0));
      final applies = quark.calls.where((c) => c.startsWith('apply('));
      expect(applies, hasLength(1));
      expect(
        applies.single,
        allOf(
          startsWith('apply(pasted, '),
          contains('sd1:camera/0.jpg'),
          contains('sd1:camera/49.jpg'),
          endsWith('false)'),
        ),
      );
      expect(quark.applied, copied);
      expect(controller.selectionMode, isFalse);
    });

    test('a refused Apply preset keeps the selection', () async {
      final (quark, controller) = await selecting();
      quark.failApply = true;
      selectQuarkPhotos(controller);
      const preset = PhotoPreset(
        id: 'warm',
        name: 'Warm',
        adjustments: PhotoAdjustments(),
      );

      final outcome = await controller.applyPresetToSelected(
        preset,
        asCopies: false,
      );

      expect((outcome.done, outcome.failed), (0, 3));
      expect(controller.selectedIds, hasLength(3));
    });

    test('Apply preset skips videos in a mixed selection', () async {
      final quark = _FakeQuark(total: 3)..videoOf = (i) => i == 1;
      final controller = quark.controller();
      await controller.refresh();
      controller.enterSelectionMode();
      selectQuarkPhotos(controller);
      quark.calls.clear();
      expect(controller.selectedPhotoCount, 2);
      const preset = PhotoPreset(
        id: 'warm',
        name: 'Warm',
        adjustments: PhotoAdjustments(),
      );

      final outcome = await controller.applyPresetToSelected(
        preset,
        asCopies: false,
      );

      expect((outcome.done, outcome.failed), (2, 0));
      final applies = quark.calls.where((c) => c.startsWith('apply('));
      expect(applies, hasLength(1));
      expect(
        applies.single,
        allOf(
          contains('sd1:camera/0.jpg'),
          contains('sd1:camera/2.jpg'),
          isNot(contains('camera/1.mp4')),
        ),
      );
      expect(controller.selectionMode, isFalse);
    });

    test('Apply preset does nothing when only videos are selected', () async {
      final quark = _FakeQuark(total: 2)..videoOf = (_) => true;
      final controller = quark.controller();
      await controller.refresh();
      controller.enterSelectionMode();
      selectQuarkPhotos(controller);
      quark.calls.clear();
      expect(controller.selectedPhotoCount, 0);
      const preset = PhotoPreset(
        id: 'warm',
        name: 'Warm',
        adjustments: PhotoAdjustments(),
      );

      final outcome = await controller.applyPresetToSelected(
        preset,
        asCopies: false,
      );

      expect(outcome.total, 0);
      expect(quark.calls, isEmpty);
      expect(controller.selectionMode, isTrue);
    });

    test('a device photo in the selection starts no Quark action', () async {
      final (quark, controller) = await selecting();
      controller
        ..toggleSelection('sd1:camera/0.jpg')
        ..toggleSelection('asset:dev1');
      expect(controller.selectionHasDevicePhoto, isTrue);

      for (final act in [
        controller.favoriteSelected,
        controller.downloadSelected,
        controller.copySelected,
        controller.deleteSelected,
      ]) {
        expect((await act()).total, 0);
      }

      expect(quark.calls, isEmpty);
      expect(controller.selectedIds, hasLength(2));
    });
  });

  // The Days zoom level heads each day (#4494), where the grid used to head
  // each month (#979).
  group('day sections (#979, #4494)', () {
    int secondsAt(DateTime date) => date.millisecondsSinceEpoch ~/ 1000;
    String day(DateTime d) => '${CalendarLabels.dayTitle(d)}, ${d.year}';

    test('splits Quark photos into day runs under the date sort', () async {
      final quark = _FakeQuark(total: 3)
        ..mtimeOf = (i) => secondsAt(
          i < 2 ? DateTime(2025, 3, 10, 12 - i) : DateTime(2025, 2, 20),
        );
      final controller = quark.controller();

      await controller.refresh();

      expect(controller.photoSections!.map((s) => (s.label, s.count)), [
        (day(DateTime(2025, 3, 10)), 2),
        (day(DateTime(2025, 2, 20)), 1),
      ]);
    });

    test('heads a run of slots not loaded by the month the Quark puts it '
        'in (#4494)', () async {
      // 120 photos, a day apart, from March 31st back.
      final quark = _FakeQuark(total: 120)
        ..mtimeOf = (i) =>
            secondsAt(DateTime(2025, 3, 31, 12).subtract(Duration(days: i)));
      final controller = quark.controller();

      await controller.refresh();

      final sections = controller.photoSections!;
      expect(sections.first.label, day(DateTime(2025, 3, 31)));
      // Day 50 on is not loaded: February from the 9th back, then January,
      // then the rest of 2024.
      expect(sections.skip(50).map((s) => (s.label, s.count)), [
        ('February 2025', 9),
        ('January 2025', 31),
        ('December 2024', 30),
      ]);
      expect(controller.timeline.map((m) => (m.id, m.count)), [
        ('2025-03', 31),
        ('2025-02', 28),
        ('2025-01', 31),
        ('2024-12', 30),
      ]);
      // March's photos are on hand, February's first nineteen too.
      expect(controller.timeline[1].photos, hasLength(16));
      expect(controller.timeline[2].photos, isEmpty);
    });

    test('the sections always cover every photo the grid shows', () async {
      final quark = _FakeQuark(total: 60)
        ..mtimeOf = (i) => secondsAt(DateTime(2025, 1 + i % 3));
      final controller = quark.controller();

      await controller.refresh();
      controller.selectCategory(PhotoCategory.all);

      final counted = controller.photoSections!.fold<int>(
        0,
        (sum, s) => sum + s.count,
      );
      expect(counted, controller.photos.length);
    });

    test('a photo with no date lands under Unknown date', () async {
      final controller = _FakeQuark(total: 1).controller();

      await controller.refresh();

      expect(controller.photoSections!.single.label, 'Unknown date');
    });

    test('an album groups by when each photo joined it', () async {
      final controller = _FakeQuark().controller();
      await controller.loadAlbums();

      await controller.showAlbum(1);

      expect(controller.photoSections!.single.label, day(DateTime(2024)));
    });

    test(
      'the taken sort heads each photo by when it was taken (#2592)',
      () async {
        AppSettings.instance.photoSortField.value = PhotoSortField.taken;
        final uploaded = secondsAt(DateTime(2026, 9, 29));
        final quark = _FakeQuark(total: 2)
          ..mtimeOf = ((_) => uploaded)
          ..takenOf = (i) => i == 0 ? secondsAt(DateTime(2019, 3, 5)) : null;
        final controller = quark.controller();

        await controller.refresh();

        // A photo the Quark has no capture date for stands in its date added.
        expect(controller.photoSections!.map((s) => s.label), [
          day(DateTime(2019, 3, 5)),
          day(DateTime(2026, 9, 29)),
        ]);
      },
    );

    test('the taken sort says it is organizing while dates are pending, then '
        're-sections once they land (#3356)', () async {
      AppSettings.instance.photoSortField.value = PhotoSortField.taken;
      final uploaded = secondsAt(DateTime(2026, 10, 1));
      final quark = _FakeQuark(total: 3)
        ..mtimeOf = ((_) => uploaded)
        ..pendingDates = 3;
      final controller = quark.controller();
      addTearDown(controller.dispose);

      await controller.refresh();

      // Not one giant section under the upload month.
      expect(controller.isOrganizingDates, isTrue);
      expect(controller.photoSections!.map((s) => (s.label, s.count)), [
        ('Organizing dates\u2026', 3),
      ]);

      // The Quark reads the dates; the controller asks again on its own.
      quark
        ..pendingDates = 0
        ..takenOf = (i) => secondsAt(DateTime(2022, 9 - i, 22));
      final asked = quark.calls.where((c) => c == 'getPhotos(0)').length;
      await pumpEventQueue();

      expect(
        quark.calls.where((c) => c == 'getPhotos(0)').length,
        greaterThan(asked),
      );
      expect(controller.isOrganizingDates, isFalse);
      expect(controller.photoSections!.map((s) => s.label), [
        day(DateTime(2022, 9, 22)),
        day(DateTime(2022, 8, 22)),
        day(DateTime(2022, 7, 22)),
      ]);
    });

    test(
      'says when the photo folders setting leaves folders out (#4172)',
      () async {
        final quark = _FakeQuark(total: 1);
        final controller = quark.controller();
        addTearDown(controller.dispose);

        await controller.refresh();
        expect(controller.isFolderFiltered, isFalse);

        quark.folderFilter = true;
        await controller.refresh();
        expect(controller.isFolderFiltered, isTrue);
      },
    );

    test('pending dates do not hold back the added sort', () async {
      final quark = _FakeQuark(total: 1)
        ..mtimeOf = ((_) => secondsAt(DateTime(2026, 10, 1)))
        ..pendingDates = 1;
      final controller = quark.controller();
      addTearDown(controller.dispose);

      await controller.refresh();

      expect(controller.isOrganizingDates, isFalse);
      expect(controller.photoSections!.single.label, day(DateTime(2026, 10)));
    });

    test('the added sort heads by date added, whatever was taken', () async {
      final uploaded = secondsAt(DateTime(2026, 9, 29));
      final quark = _FakeQuark(total: 1)
        ..mtimeOf = ((_) => uploaded)
        ..takenOf = (_) => secondsAt(DateTime(2019, 3, 5));
      final controller = quark.controller();

      await controller.refresh();

      expect(
        controller.photoSections!.single.label,
        day(DateTime(2026, 9, 29)),
      );
    });

    test(
      'an album under the taken sort groups by when each was taken',
      () async {
        AppSettings.instance.photoSortField.value = PhotoSortField.taken;
        final quark = _FakeQuark()..albumTakenOf = (_) => DateTime(2019, 3, 5);
        final controller = quark.controller();
        await controller.loadAlbums();

        await controller.showAlbum(1);

        expect(
          controller.photoSections!.single.label,
          day(DateTime(2019, 3, 5)),
        );
      },
    );

    test('the name sort draws no headers', () async {
      final quark = _FakeQuark()..mtimeOf = (i) => secondsAt(DateTime(2025, 3));
      final controller = quark.controller();
      await controller.refresh();

      await controller.setSort(PhotoSortField.name, PhotoSortOrder.asc);

      expect(controller.photoSections, isNull);
    });
  });

  group('timeline and zoom levels (#4494)', () {
    int secondsAt(DateTime date) => date.millisecondsSinceEpoch ~/ 1000;

    // 100 photos, 10 per month from October 2025 back.
    _FakeQuark library() =>
        _FakeQuark(total: 100)
          ..mtimeOf = (i) => secondsAt(DateTime(2025, 10 - i ~/ 10, 15));

    test('counts the library per month from the Quark, and the device '
        'after it in All photos', () async {
      final quark = library();
      final controller = quark.controller();
      await controller.refresh();

      expect(quark.calls, contains('timeline'));
      final months = controller.timeline;
      expect(months, hasLength(10));
      expect(months.first.id, '2025-10');
      expect(months.last.id, '2025-01');
      expect(months.fold<int>(0, (n, m) => n + m.count), 100);
      // Loaded months carry photos for their covers; the rest wait.
      expect(months.first.photos, hasLength(10));
      expect(months.last.photos, isEmpty);

      controller.selectCategory(PhotoCategory.all);
      // The device photo has no date, so it joins nothing: still 100.
      expect(controller.timeline.fold<int>(0, (n, m) => n + m.count), 100);
    });

    test(
      'a small library is counted from its own dates, without asking',
      () async {
        final quark = _FakeQuark(total: 20)
          ..mtimeOf = (i) => secondsAt(DateTime(2025, 3 - i ~/ 10, 1));
        final controller = quark.controller();
        await controller.refresh();

        expect(quark.calls, isNot(contains('timeline')));
        expect(controller.timeline.map((m) => (m.id, m.count)), [
          ('2025-03', 10),
          ('2025-02', 10),
        ]);
      },
    );

    test('an album is counted from its own items', () async {
      final controller = _FakeQuark().controller();
      await controller.loadAlbums();
      await controller.showAlbum(1);

      expect(controller.timeline.single.id, '2024-01');
    });

    test('maps photos to tiles and months to their first photo', () async {
      final controller = library().controller();
      await controller.refresh();

      expect(controller.firstPhotoOf(year: 2025, month: 7), 30);
      expect(controller.firstPhotoOf(year: 2024), isNull);
      expect(controller.monthOfPhoto(35), (year: 2025, month: 7));
      expect(controller.tileOfPhoto(35), 35);
      expect(controller.photoOfTile(35), 35);
    });

    test('a name sort, a search and organizing dates have no levels and '
        'no timeline', () async {
      final controller = library().controller();
      await controller.refresh();
      controller.setZoomLevel(PhotoZoomLevel.years);
      expect(controller.zoomLevel, PhotoZoomLevel.years);

      controller.setSearchQuery('1');
      expect(controller.showsTimeline, isFalse);
      expect(controller.zoomLevel, PhotoZoomLevel.days);
      expect(controller.timeline, isEmpty);
      controller.setSearchQuery('');
      expect(controller.zoomLevel, PhotoZoomLevel.years);

      await controller.setSort(PhotoSortField.name, PhotoSortOrder.asc);
      expect(controller.showsTimeline, isFalse);
      expect(controller.zoomLevel, PhotoZoomLevel.days);
    });

    test(
      'a month or year row asks for the page its first photos are on',
      () async {
        final quark = _FakeQuark(total: 400)
          ..mtimeOf = (i) => secondsAt(DateTime(2025, 12 - i ~/ 40, 15));
        final controller = quark.controller();
        await controller.refresh();

        controller.loadMonth(
          controller.timeline.firstWhere((m) => m.id == '2025-06'),
        );
        await pumpEventQueue();
        // June starts at photo 240, and its row of tiles runs on into the
        // page from 250.
        expect(quark.calls.where((c) => c.startsWith('getPhotos')), [
          'getPhotos(0)',
          'getPhotos(200)',
          'getPhotos(250)',
        ]);
      },
    );

    test(
      'setSort reloads with the new field and order and persists it',
      () async {
        final quark = _FakeQuark();
        final controller = quark.controller();
        await controller.refresh();
        final callsBefore = quark.calls
            .where((c) => c.startsWith('getPhotos'))
            .length;

        await controller.setSort(PhotoSortField.name, PhotoSortOrder.asc);

        expect(controller.sortField, PhotoSortField.name);
        expect(controller.sortOrder, PhotoSortOrder.asc);
        expect(quark.lastPhotosSort, PhotoSortField.name);
        expect(quark.lastPhotosOrder, PhotoSortOrder.asc);
        expect(
          quark.calls.where((c) => c.startsWith('getPhotos')).length,
          greaterThan(callsBefore),
        );
        expect(AppSettings.instance.photoSortField.value, PhotoSortField.name);
        expect(AppSettings.instance.photoSortOrder.value, PhotoSortOrder.asc);
      },
    );

    test(
      'setSort is a no-op for the field and order already showing',
      () async {
        final quark = _FakeQuark();
        final controller = quark.controller();
        await controller.refresh();
        final callsBefore = quark.calls
            .where((c) => c.startsWith('getPhotos'))
            .length;

        await controller.setSort(PhotoSortField.added, PhotoSortOrder.desc);

        expect(
          quark.calls.where((c) => c.startsWith('getPhotos')).length,
          callsBefore,
        );
      },
    );

    test(
      'failed page fetch does not notify or re-fetch until refresh (#4564)',
      () async {
        final quark = library();
        final controller = quark.controller();
        await controller.refresh();
        quark.calls.clear();

        quark.photosError = const ApiException(500);
        var notifications = 0;
        controller.addListener(() => notifications++);

        controller.loadTile(60);
        await pumpEventQueue();
        expect(quark.calls, ['getPhotos(50)']);
        expect(notifications, 0);

        // Calling loadTile again for the failed page does not loop.
        controller.loadTile(60);
        await pumpEventQueue();
        expect(quark.calls, ['getPhotos(50)']);
        expect(notifications, 0);

        // Refresh clears failed pages so it can succeed next time.
        quark.photosError = null;
        await controller.refresh();
        quark.calls.clear();
        controller.loadTile(60);
        await pumpEventQueue();
        expect(quark.calls, ['getPhotos(50)']);
        expect(controller.photos[60].isPlaceholder, isFalse);
      },
    );

    test(
      'empty or short page fetch does not loop on repeated loadTile (#4564)',
      () async {
        final quark = library();
        final controller = quark.controller();
        await controller.refresh();
        quark.calls.clear();

        // Server returns 0 photos for page 1 while reporting the same total.
        quark.pageLengthOverride = (offset) => offset == 50 ? 0 : null;
        var notifications = 0;
        controller.addListener(() => notifications++);

        controller.loadTile(60);
        await pumpEventQueue();
        expect(quark.calls, ['getPhotos(50)']);
        expect(notifications, 0);

        controller.loadTile(60);
        await pumpEventQueue();
        expect(quark.calls, ['getPhotos(50)']);
      },
    );

    test(
      'page response with changed total triggers a refresh (#4564)',
      () async {
        final quark = library();
        final controller = quark.controller();
        await controller.refresh();
        quark.calls.clear();

        // Library shrank on the server from 100 to 60.
        quark.total = 60;
        controller.loadTile(60);
        await pumpEventQueue();

        expect(controller.photos, hasLength(60));
      },
    );

    test('loadTile after dispose does not fetch (#4564)', () async {
      final quark = library();
      final controller = quark.controller();
      await controller.refresh();
      quark.calls.clear();

      controller.dispose();
      controller.loadTile(60);
      await pumpEventQueue();

      expect(quark.calls, isEmpty);
    });

    test(
      'entering selection mode resets zoom to Days and blocks zoom changes (#4564)',
      () async {
        final controller = library().controller();
        await controller.refresh();
        controller.setZoomLevel(PhotoZoomLevel.years);
        expect(controller.zoomLevel, PhotoZoomLevel.years);

        controller.enterSelectionMode();
        expect(controller.zoomLevel, PhotoZoomLevel.days);

        controller.setZoomLevel(PhotoZoomLevel.months);
        expect(controller.zoomLevel, PhotoZoomLevel.days);

        controller.exitSelectionMode();
        expect(controller.zoomLevel, PhotoZoomLevel.days);
      },
    );

    test(
      'entering selection mode to add to album resets zoom to Days (#4564)',
      () async {
        final controller = library().controller();
        await controller.refresh();
        controller.setZoomLevel(PhotoZoomLevel.months);
        expect(controller.zoomLevel, PhotoZoomLevel.months);

        controller.enterSelectionMode(
          addingTo: const AlbumItem(id: 1, name: 'Trips'),
        );
        expect(controller.zoomLevel, PhotoZoomLevel.days);
      },
    );

    test(
      'undated-only view disables showsTimeline and falls back to Days (#4564)',
      () async {
        final quark = _FakeQuark(total: 3);
        // Device asset with no date (createDateSecond == null).
        quark.deviceAssets = [
          AssetEntity(id: 'undated1', typeInt: 1, width: 1, height: 1),
        ];
        final controller = quark.controller();
        await controller.refresh();
        controller.setZoomLevel(PhotoZoomLevel.years);

        controller.selectCategory(PhotoCategory.mobile);
        expect(controller.photos, hasLength(1));
        expect(controller.timeline, isEmpty);
        expect(controller.showsTimeline, isFalse);
        expect(controller.zoomLevel, PhotoZoomLevel.days);
      },
    );

    test(
      'selectablePhotoCount excludes placeholders and album members (#4564)',
      () async {
        final quark = library();
        final controller = quark.controller();
        await controller.refresh();

        // Only page 0 (50 photos) is loaded out of 100 slots.
        expect(controller.photos, hasLength(100));
        expect(controller.selectablePhotoCount, 50);

        controller.enterSelectionMode();
        controller.selectAll();
        expect(controller.selectedIds.length, controller.selectablePhotoCount);

        // When adding to an album that already holds 1 loaded photo, that photo
        // is excluded from selectablePhotoCount too.
        controller.enterSelectionMode(
          addingTo: const AlbumItem(id: 1, name: 'Trips'),
        );
        await pumpEventQueue();
        expect(controller.albumMemberIds, {'sd1:camera/1.jpg'});
        expect(controller.selectablePhotoCount, 49);
        controller.selectAll();
        expect(controller.selectedIds.length, controller.selectablePhotoCount);
      },
    );

    test(
      'slideshowIndexOfTile maps sparse tile index after placeholders (#4564)',
      () async {
        final quark = _FakeQuark(total: 150)
          ..mtimeOf = (i) => secondsAt(DateTime(2025, 10 - i ~/ 20, 15));
        final controller = quark.controller();
        await controller.refresh();

        // Load page 2 (indices 100..149) leaving page 1 (50..99) as placeholders.
        controller.loadTile(105);
        await pumpEventQueue();

        expect(controller.photos[60].isPlaceholder, isTrue);
        expect(controller.photos[105].isPlaceholder, isFalse);
        // slideshowPhotos skips the 50 placeholders, so tile 105 sits at 55.
        final mapped = controller.slideshowIndexOfTile(105);
        expect(mapped, 55);
        expect(
          controller.slideshowPhotos[mapped].id,
          controller.photos[105].id,
        );
        // Unloaded placeholder falls back to 0.
        expect(controller.slideshowIndexOfTile(60), 0);
      },
    );

    test(
      'stepping onto an unloaded video loads its page so videoAt finds it (#4564)',
      () async {
        final quark = library()..videoOf = (i) => i == 60;
        final controller = quark.controller();
        await controller.refresh();

        // Before page 1 loads, tile 60 is a placeholder so videoAt is null.
        expect(controller.videoAt(60), isNull);

        final (bytes, name, _, _) = await controller.loadPhotoAt(60);
        expect(bytes, isNull);
        expect(name, '60.mp4');
        expect(controller.videoAt(60), isNotNull);
        expect(controller.videoAt(60)!.name, '60.mp4');
      },
    );

    test(
      'All category with repeated month/year exposes distinct startIndex and occurrence (#4564)',
      () async {
        final quark = _FakeQuark(total: 20)
          ..mtimeOf = ((i) => secondsAt(
            i < 10 ? DateTime(2025, 3, 15) : DateTime(2024, 12, 15),
          ))
          ..deviceAssets = [
            AssetEntity(
              id: 'mob1',
              typeInt: 1,
              width: 1,
              height: 1,
              createDateSecond: secondsAt(DateTime(2025, 3, 10)),
            ),
            AssetEntity(
              id: 'mob2',
              typeInt: 1,
              width: 1,
              height: 1,
              createDateSecond: secondsAt(DateTime(2025, 3, 5)),
            ),
          ];
        final controller = quark.controller();
        await controller.refresh();
        controller.selectCategory(PhotoCategory.all);

        final months = controller.timeline;
        expect(months.map((m) => (m.id, m.count, m.startIndex)), [
          ('2025-03', 10, 0),
          ('2024-12', 10, 10),
          ('2025-03', 2, 20),
        ]);
        expect(controller.firstPhotoOf(year: 2025, month: 3), 0);
        expect(
          controller.firstPhotoOf(year: 2025, month: 3, occurrence: 1),
          20,
        );
        expect(controller.firstPhotoOf(year: 2025), 0);
        expect(controller.firstPhotoOf(year: 2025, occurrence: 1), 20);
      },
    );
  });

  group('filter (#3567)', () {
    Iterable<String> listings(_FakeQuark quark) =>
        quark.calls.where((c) => c.startsWith('getPhotos'));
    List<String> ids(PhotosController c) => [
      for (final photo in c.photos)
        if (!photo.isPlaceholder) photo.id,
    ];
    int count(PhotosController c, PhotoCategory category) =>
        c.categories.firstWhere((entry) => entry.id == category.name).count;

    test('a tag filter lists the library again, Quark photos only', () async {
      final quark = _FakeQuark(total: 6)
        ..tagged = {
          7: {1, 4},
        };
      final controller = quark.controller();
      await controller.refresh();
      await controller.selectCategory(PhotoCategory.all);
      expect(controller.photos, hasLength(7));
      quark.calls.clear();

      final listed = controller.setFilter(const PhotoFilter(tagIds: [7]));
      // What the last filter listed goes at once, and the grid waits.
      expect(controller.photos, isEmpty);
      expect(controller.isRelisting, isTrue);
      await listed;

      expect(listings(quark), ['getPhotos(0, tags: 7)']);
      expect(ids(controller), ['sd1:camera/1.jpg', 'sd1:camera/4.jpg']);
      expect(controller.isRelisting, isFalse);
      expect(controller.filter, const PhotoFilter(tagIds: [7]));
      // A device photo has no Quark record to carry a tag.
      expect(count(controller, PhotoCategory.mobile), 0);
      expect(count(controller, PhotoCategory.all), 2);

      quark.calls.clear();
      await controller.setFilter(PhotoFilter.none);
      expect(listings(quark), ['getPhotos(0)']);
      expect(controller.photos, hasLength(7));
    });

    test('the Favorites tab pages through favorite=true', () async {
      final quark = _FakeQuark(total: 200)
        ..favorites = {for (var i = 0; i < 200; i += 2) 'sd1:camera/$i.jpg'};
      final controller = quark.controller();
      await controller.refresh();
      quark.calls.clear();

      await controller.selectCategory(PhotoCategory.favorites);

      // Every favorite in the library is laid out, not only those among the
      // pages already loaded.
      expect(controller.photoCount, 100);
      expect(listings(quark), ['getPhotos(0, favorite)']);
      expect(quark.lastTimelineFilter, const PhotoFilter(favorites: true));
      // The Quark category keeps the library's count.
      expect(count(controller, PhotoCategory.quark), 200);

      controller.loadTile(80);
      await pumpEventQueue();
      expect(listings(quark), [
        'getPhotos(0, favorite)',
        'getPhotos(50, favorite)',
      ]);
      expect(controller.photos[80].id, 'sd1:camera/160.jpg');
      expect(controller.photos.every((p) => p.isFavorite), isTrue);

      // Leaving the tab lists the whole library again.
      quark.calls.clear();
      await controller.selectCategory(PhotoCategory.quark);
      expect(listings(quark), ['getPhotos(0)']);
      expect(controller.photoCount, 200);
    });

    test('un-starring on the Favorites tab lists it again', () async {
      final quark = _FakeQuark(total: 4)
        ..favorites = {'sd1:camera/1.jpg', 'sd1:camera/3.jpg'};
      final controller = quark.controller();
      await controller.refresh();
      await controller.selectCategory(PhotoCategory.favorites);
      expect(ids(controller), ['sd1:camera/1.jpg', 'sd1:camera/3.jpg']);

      await controller.toggleFavorite('sd1:camera/1.jpg');

      expect(ids(controller), ['sd1:camera/3.jpg']);
    });

    test('a filter change keeps the chosen sort', () async {
      final quark = _FakeQuark(total: 6)
        ..tagged = {
          7: {1, 4},
        };
      final controller = quark.controller();
      await controller.refresh();
      await controller.setSort(PhotoSortField.name, PhotoSortOrder.asc);

      await controller.setFilter(const PhotoFilter(tagIds: [7]));

      expect(controller.sortField, PhotoSortField.name);
      expect(controller.sortOrder, PhotoSortOrder.asc);
      expect(quark.lastPhotosSort, PhotoSortField.name);
      expect(quark.lastPhotosOrder, PhotoSortOrder.asc);
      expect(quark.lastPhotosFilter, const PhotoFilter(tagIds: [7]));
    });

    test('a search and the open album list under the filter', () async {
      final quark = _FakeQuark(total: 20)
        ..tagged = {
          7: {1, 11, 12},
        }
        ..albumFiles = {
          1: ['camera/1.jpg'],
        };
      final controller = quark.controller();
      await controller.refresh();
      controller.setSearchQuery('1');
      await pumpEventQueue();
      quark.calls.clear();

      await controller.setFilter(const PhotoFilter(tagIds: [7], q: ' 11 '));

      expect(controller.searchQuery, '11');
      expect(listings(quark), contains('getPhotos(0, q: 11, tags: 7)'));
      expect(ids(controller), ['sd1:camera/11.jpg']);

      // The album asks with the search too, since the Quark matches captions
      // (#4176).
      await controller.showAlbum(1);
      expect(
        quark.lastAlbumItemsFilter,
        const PhotoFilter(tagIds: [7], q: '11'),
      );
    });

    test('a change of q alone searches without listing again', () async {
      final quark = _FakeQuark(total: 20);
      final controller = quark.controller();
      await controller.refresh();
      quark.calls.clear();

      await controller.setFilter(const PhotoFilter(q: '11'));
      await pumpEventQueue();

      expect(listings(quark), ['getPhotos(0, q: 11)']);
      expect(controller.isRelisting, isFalse);
    });

    test(
      'changing filter on the Favorites tab keeps Quark and All counts accurate',
      () async {
        final quark = _FakeQuark(total: 10)
          ..favorites = {
            'sd1:camera/1.jpg',
            'sd1:camera/2.jpg',
            'sd1:camera/5.jpg',
          }
          ..tagged = {
            7: {1, 3, 4},
          };
        final controller = quark.controller();
        await controller.refresh();
        expect(count(controller, PhotoCategory.quark), 10);
        expect(count(controller, PhotoCategory.all), 11);

        // Switching into Favorites under the same filter makes no extra
        // library-count request.
        quark.calls.clear();
        await controller.selectCategory(PhotoCategory.favorites);
        expect(listings(quark), ['getPhotos(0, favorite)']);
        expect(count(controller, PhotoCategory.quark), 10);
        expect(count(controller, PhotoCategory.all), 11);

        // Applying a tag filter updates Quark and All counts to the tagged
        // library total.
        quark.calls.clear();
        await controller.setFilter(const PhotoFilter(tagIds: [7]));
        expect(ids(controller), ['sd1:camera/1.jpg']);
        expect(count(controller, PhotoCategory.quark), 3);
        expect(count(controller, PhotoCategory.all), 3);
        expect(count(controller, PhotoCategory.mobile), 0);

        // Clearing back to PhotoFilter.none restores the full library counts.
        quark.calls.clear();
        await controller.setFilter(PhotoFilter.none);
        expect(ids(controller), [
          'sd1:camera/1.jpg',
          'sd1:camera/2.jpg',
          'sd1:camera/5.jpg',
        ]);
        expect(count(controller, PhotoCategory.quark), 10);
        expect(count(controller, PhotoCategory.all), 11);
        expect(count(controller, PhotoCategory.mobile), 1);

        // Setting PhotoFilter(favorites: true) matches the Favorites tab
        // listing, so it updates counts directly without an extra request.
        quark.calls.clear();
        await controller.setFilter(const PhotoFilter(favorites: true));
        expect(listings(quark), ['getPhotos(0, favorite)']);
        expect(count(controller, PhotoCategory.quark), 3);
        expect(count(controller, PhotoCategory.all), 3);

        // Clearing PhotoFilter(favorites: true) back to PhotoFilter.none
        // refreshes the unfiltered library counts again.
        await controller.setFilter(PhotoFilter.none);
        expect(count(controller, PhotoCategory.quark), 10);
        expect(count(controller, PhotoCategory.all), 11);
      },
    );

    test(
      'a failed library count on the Favorites tab does not break the listing',
      () async {
        var failLibraryCount = false;
        final controller = PhotosController(
          isWeb: false,
          countDevices: false,
          activeHost: () => 'https://quark.local',
          listCache: PhotosListCache(scope: () => 'test'),
          albumsCache: AlbumsCache(scope: () => 'test'),
          listAlbums: ({bool tree = false}) async => const [],
          listFavoriteKeys: () async => {'sd1:camera/1.jpg'},
          loadDeviceAssets: () async => const [],
          getRecentPhotos:
              ({
                int offset = 0,
                int limit = 50,
                PhotoSortField sort = PhotoSortField.added,
                PhotoSortOrder order = PhotoSortOrder.desc,
                PhotoFilter filter = PhotoFilter.none,
              }) async => wire.PaginatedPhotosResponse(
                photos: const [],
                total: 0,
                offset: offset,
                limit: limit,
              ),
          getPhotos:
              ({
                int offset = 0,
                int limit = 50,
                String? serial,
                PhotoSortField sort = PhotoSortField.added,
                PhotoSortOrder order = PhotoSortOrder.desc,
                PhotoFilter filter = PhotoFilter.none,
              }) async {
                if (failLibraryCount && !filter.favorites) {
                  throw const ApiException(500);
                }
                final photos = filter.favorites
                    ? [_wirePhoto(1)]
                    : [_wirePhoto(0), _wirePhoto(1), _wirePhoto(2)];
                return wire.PaginatedPhotosResponse(
                  photos: photos.take(limit).toList(),
                  total: photos.length,
                  offset: offset,
                  limit: limit,
                );
              },
        );
        await controller.refresh();
        await controller.selectCategory(PhotoCategory.favorites);

        failLibraryCount = true;
        await controller.setFilter(const PhotoFilter(tagIds: [7]));

        expect(ids(controller), ['sd1:camera/1.jpg']);
        expect(controller.quarkUnreachable, isFalse);
      },
    );

    test(
      'enterSelectionMode(addingTo:) loads unfiltered album members when filtered',
      () async {
        final quark = _FakeQuark(total: 6)
          ..tagged = {
            7: {1},
          }
          ..albumFiles = {
            1: ['camera/1.jpg', 'camera/2.jpg'],
          };
        final controller = quark.controller();
        await controller.refresh();
        await controller.setFilter(const PhotoFilter(tagIds: [7]));
        await controller.showAlbum(1);
        expect(ids(controller), ['sd1:camera/1.jpg']);

        quark.calls.clear();
        final album = controller.albums.firstWhere((a) => a.id == 1);
        controller.enterSelectionMode(addingTo: album);
        await pumpEventQueue();

        expect(quark.calls, contains('items(1)'));
        expect(controller.albumMemberIds, {
          'sd1:camera/1.jpg',
          'sd1:camera/2.jpg',
        });

        // Without a filter, the showing album's items are still reused directly.
        controller.exitSelectionMode();
        await controller.setFilter(PhotoFilter.none);
        await controller.showAlbum(1);
        quark.calls.clear();
        controller.enterSelectionMode(addingTo: album);
        await pumpEventQueue();

        expect(quark.calls, isNot(contains('items(1)')));
        expect(controller.albumMemberIds, {
          'sd1:camera/1.jpg',
          'sd1:camera/2.jpg',
        });
      },
    );

    test(
      'marking or deleting on the Favorites tab keeps Quark and All counts accurate',
      () async {
        final quark = _FakeQuark(total: 6)
          ..removeOnDelete = true
          ..favorites = {'sd1:camera/1.jpg', 'sd1:camera/3.jpg'};
        final controller = quark.controller();
        await controller.refresh();
        await controller.selectCategory(PhotoCategory.favorites);
        expect(count(controller, PhotoCategory.quark), 6);
        expect(count(controller, PhotoCategory.all), 7);

        // Even if the follow-up refresh fails, markSelected's optimistic
        // update decrements Quark and All immediately.
        quark.photosError = const ApiException(500);
        controller.enterSelectionMode();
        controller.toggleSelection('sd1:camera/1.jpg');
        await controller.markSelected(PhotoMark.archived);

        expect(ids(controller), ['sd1:camera/3.jpg']);
        expect(count(controller, PhotoCategory.quark), 5);
        expect(count(controller, PhotoCategory.all), 6);

        quark.photosError = null;
        await controller.deletePhoto('sd1:camera/3.jpg');
        expect(ids(controller), isEmpty);
        expect(count(controller, PhotoCategory.quark), 4);
        expect(count(controller, PhotoCategory.all), 5);
      },
    );
  });

  group('categories', () {
    test('filters by source and favorites, and folds the picker', () async {
      final quark = _FakeQuark()..favorites = {'sd1:camera/2.jpg'};
      final controller = quark.controller();
      await controller.refresh();
      controller.toggleCategoriesExpanded();

      controller.selectCategory(PhotoCategory.mobile);
      expect(controller.photos.map((p) => p.id), ['asset:dev1']);
      expect(controller.photos.single.isRemote, isFalse);
      expect(controller.categoriesExpanded, isFalse);

      controller.selectCategory(PhotoCategory.all);
      expect(controller.photos, hasLength(4));

      await controller.selectCategory(PhotoCategory.favorites);
      expect(controller.photos.map((p) => p.id), ['sd1:camera/2.jpg']);
      expect(controller.hasMore, isFalse);
    });

    test('the web only ever shows Quark photos', () async {
      final controller = PhotosController(
        isWeb: true,
        activeHost: () => null,
        listAlbums: ({bool tree = false}) async => [],
      );

      await controller.refresh();

      expect(controller.showsCategories, isFalse);
      controller.selectCategory(PhotoCategory.mobile);
      expect(controller.photos, isEmpty);
    });
  });

  group('favorites', () {
    test('toggling updates the star and the favorites count', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();

      await controller.toggleFavorite('sd1:camera/1.jpg');

      expect(quark.calls, contains('toggle(camera/1.jpg)'));
      expect(controller.photos[1].isFavorite, isTrue);
      await controller.toggleFavorite('sd1:camera/1.jpg');
      expect(controller.photos[1].isFavorite, isFalse);
    });

    test(
      'toggling reloads the albums so the Favorites count follows',
      () async {
        final quark = _FakeQuark();
        final controller = quark.controller();
        await controller.refresh();
        quark.calls.clear();
        quark.albums = [
          _album(3, 'Favorites', smartType: 'favorites', count: 1),
        ];

        await controller.toggleFavorite('sd1:camera/1.jpg');

        expect(quark.calls, ['toggle(camera/1.jpg)', 'listAlbums']);
        expect(controller.albums.single.itemCount, 1);
      },
    );

    test('device photos cannot be favorited', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();

      await controller.toggleFavorite('asset:dev1');

      expect(quark.calls.where((c) => c.startsWith('toggle')), isEmpty);
    });

    test('a failure propagates and leaves the star alone', () async {
      final quark = _FakeQuark()..favoriteError = const ApiException(500);
      final controller = quark.controller();
      await controller.refresh();

      await expectLater(
        controller.toggleFavorite('sd1:camera/1.jpg'),
        throwsA(isA<ApiException>()),
      );
      expect(controller.photos[1].isFavorite, isFalse);
    });
  });

  group('selection', () {
    test('a long press starts selecting with that photo selected', () async {
      final controller = _FakeQuark().controller();
      await controller.refresh();

      controller.selectFromLongPress('sd1:camera/0.jpg');
      expect(controller.selectionMode, isTrue);
      expect(controller.selectedIds, {'sd1:camera/0.jpg'});

      controller.selectFromLongPress('sd1:camera/0.jpg');
      expect(controller.selectedIds, isEmpty);
      expect(controller.selectionMode, isTrue);
    });

    test(
      'select all takes every photo on screen, and deselect all none',
      () async {
        final controller = _FakeQuark().controller();
        await controller.refresh();
        controller.enterSelectionMode();

        controller.selectAll();
        expect(controller.selectedIds, {
          for (final photo in controller.photos) photo.id,
        });
        expect(controller.selectedIds, isNotEmpty);

        controller.deselectAll();
        expect(controller.selectedIds, isEmpty);
        expect(controller.selectionMode, isTrue);
      },
    );

    group('range and drag (#4171)', () {
      test('a shift-click selects every photo between it and the last one '
          'picked, in grid order, in one rebuild', () async {
        final controller = _FakeQuark(total: 60).controller();
        await controller.refresh();
        final ids = [for (final photo in controller.photos) photo.id];
        controller.selectFromLongPress(ids[2]);
        var rebuilds = 0;
        controller.addListener(() => rebuilds++);

        controller.selectRangeTo(ids[39]);

        expect(controller.selectedIds, ids.sublist(2, 40).toSet());
        expect(controller.selectedIds, hasLength(38));
        expect(rebuilds, 1);
      });

      test('a range adds to what was selected and runs either way', () async {
        final controller = _FakeQuark(total: 20).controller();
        await controller.refresh();
        final ids = [for (final photo in controller.photos) photo.id];
        controller
          ..selectFromLongPress(ids[15])
          ..toggleSelection(ids[8]);

        controller.selectRangeTo(ids[5]);

        expect(controller.selectedIds, {...ids.sublist(5, 9), ids[15]});
      });

      test('a shift-click with nothing selected starts selecting at that '
          'photo', () async {
        final controller = _FakeQuark(total: 10).controller();
        await controller.refresh();
        final ids = [for (final photo in controller.photos) photo.id];

        controller.selectRangeTo(ids[4]);

        expect(controller.selectionMode, isTrue);
        expect(controller.selectedIds, {ids[4]});

        controller.selectRangeTo(ids[6]);
        expect(controller.selectedIds, ids.sublist(4, 7).toSet());
      });

      test('a drag adds what it covers to the selection, and gives back what '
          'it no longer covers', () async {
        final controller = _FakeQuark(total: 10).controller();
        await controller.refresh();
        final ids = [for (final photo in controller.photos) photo.id];
        controller.selectFromLongPress(ids[0]);
        var rebuilds = 0;
        controller.addListener(() => rebuilds++);

        controller
          ..beginDragSelection()
          ..updateDragSelection(ids.sublist(3, 7));
        expect(controller.selectedIds, {ids[0], ...ids.sublist(3, 7)});

        // Swiping back over tiles takes them out again, but never what was
        // selected before the drag.
        controller.updateDragSelection(ids.sublist(3, 5));
        expect(controller.selectedIds, {ids[0], ...ids.sublist(3, 5)});
        controller.updateDragSelection(ids.sublist(0, 1));
        expect(controller.selectedIds, {ids[0]});
        controller.updateDragSelection(ids.sublist(0, 1));
        expect(rebuilds, 3, reason: 'an update that changes nothing is quiet');

        controller
          ..updateDragSelection(ids.sublist(1, 3))
          ..endDragSelection()
          ..updateDragSelection(ids.sublist(5, 6));
        expect(controller.selectedIds, ids.sublist(0, 3).toSet());
      });

      test('a drag outside selection mode starts selecting', () async {
        final controller = _FakeQuark(total: 10).controller();
        await controller.refresh();
        final ids = [for (final photo in controller.photos) photo.id];

        controller
          ..beginDragSelection()
          ..updateDragSelection(ids.sublist(1, 3));

        expect(controller.selectionMode, isTrue);
        expect(controller.selectedIds, ids.sublist(1, 3).toSet());
      });

      test('neither a range nor a drag picks a photo the album being added '
          'to holds (#3361)', () async {
        final quark = _FakeQuark();
        final controller = quark.controller();
        await controller.refresh();
        await controller.showAlbum(1);
        controller.enterSelectionMode(
          addingTo: const AlbumItem(id: 1, name: 'Trips'),
        );
        await pumpEventQueue();
        const member = 'sd1:camera/1.jpg';
        expect(controller.albumMemberIds, {member});

        controller
          ..toggleSelection('sd1:camera/0.jpg')
          ..selectRangeTo('sd1:camera/2.jpg');
        expect(controller.selectedIds, {
          'sd1:camera/0.jpg',
          'sd1:camera/2.jpg',
        });

        controller
          ..deselectAll()
          ..beginDragSelection()
          ..updateDragSelection(['sd1:camera/0.jpg', member]);
        expect(controller.selectedIds, {'sd1:camera/0.jpg'});
      });
    });

    test('adding counts what was added, skipped and refused', () async {
      final quark = _FakeQuark()..failingAdds.add('camera/2.jpg');
      final controller = quark.controller();
      await controller.refresh();
      controller.enterSelectionMode(
        addingTo: const AlbumItem(id: 1, name: 'Trips'),
      );
      for (final id in ['sd1:camera/0.jpg', 'sd1:camera/2.jpg', 'asset:dev1']) {
        controller.toggleSelection(id);
      }

      final outcome = await controller.addSelectedToAlbum(1);

      expect((outcome.added, outcome.skipped, outcome.failed), (1, 1, 1));
      expect(quark.calls, contains('add(1, camera/0.jpg)'));
      expect(controller.selectionMode, isFalse);
      expect(controller.addingToAlbum, isNull);
      expect(controller.selectedIds, isEmpty);
    });
  });

  group('albums', () {
    test('lists favorites, then other system albums, then the user', () async {
      final controller = _FakeQuark().controller();

      await controller.loadAlbums();

      expect(controller.albums.map((a) => a.name), [
        'Favorites',
        'Inbox',
        'Trips',
      ]);
      expect(controller.albums.first.isFavorites, isTrue);
      expect(controller.albumById(1)?.name, 'Trips');
    });

    test(
      'puts To-Do right after Favorites, marked as the inbox (#978)',
      () async {
        final quark = _FakeQuark()
          ..albums = [
            _album(1, 'Trips'),
            PhotoAlbum(
              id: 4,
              name: 'To-Do',
              smartType: 'todo',
              rules: const CollectionRules(reviewDays: 30),
              createdAt: DateTime(2024),
              updatedAt: DateTime(2024),
              itemCount: 14,
            ),
            _album(3, 'Favorites', smartType: 'favorites'),
          ];
        final controller = quark.controller();

        await controller.loadAlbums();

        expect(controller.albums.map((a) => a.name), [
          'Favorites',
          'To-Do',
          'Trips',
        ]);
        final toDo = controller.albums[1];
        expect(toDo.isInbox, isTrue);
        expect(toDo.isSystem, isFalse);
        expect(toDo.itemCount, 14);
      },
    );

    group('sort (#2510)', () {
      PhotoAlbum dated(
        int id,
        String name,
        int year, {
        String? smartType,
        List<PhotoAlbum> children = const [],
      }) => PhotoAlbum(
        id: id,
        name: name,
        smartType: smartType,
        createdAt: DateTime(year),
        updatedAt: DateTime(year),
        itemCount: 0,
        children: children,
      );

      _FakeQuark quark() => _FakeQuark()
        ..albums = [
          dated(1, 'trips', 2022),
          dated(2, 'Inbox', 2020, smartType: 'inbox'),
          dated(3, 'Favorites', 2021, smartType: 'favorites'),
          dated(
            4,
            'Birthdays',
            2024,
            children: [dated(5, 'Zoe', 2019), dated(6, 'amy', 2025)],
          ),
          dated(7, 'Concerts', 2023),
        ];

      List<String> names(PhotosController c) => [
        for (final a in c.albums) a.name,
      ];

      test('defaults to A-Z, ignoring case, children included', () async {
        final controller = quark().controller();
        await controller.loadAlbums();

        expect(controller.albumSort, AlbumSort.nameAsc);
        expect(names(controller), [
          'Favorites',
          'Inbox',
          'Birthdays',
          'Concerts',
          'trips',
        ]);
        expect(controller.albums[2].children.map((a) => a.name), [
          'amy',
          'Zoe',
        ]);
      });

      test('every order keeps the system albums on top', () async {
        final controller = quark().controller();
        await controller.loadAlbums();

        final expected = {
          AlbumSort.nameDesc: ['trips', 'Concerts', 'Birthdays'],
          AlbumSort.newest: ['Birthdays', 'Concerts', 'trips'],
          AlbumSort.oldest: ['trips', 'Concerts', 'Birthdays'],
        };
        for (final MapEntry(key: sort, value: users) in expected.entries) {
          await controller.setAlbumSort(sort);
          expect(names(controller), [
            'Favorites',
            'Inbox',
            ...users,
          ], reason: sort.id);
        }
      });

      test('sorts sub-albums by the same order', () async {
        final controller = quark().controller();
        await controller.loadAlbums();

        await controller.setAlbumSort(AlbumSort.newest);

        final birthdays = controller.albums.firstWhere((a) => a.id == 4);
        expect(birthdays.children.map((a) => a.name), ['amy', 'Zoe']);

        await controller.setAlbumSort(AlbumSort.nameDesc);

        final again = controller.albums.firstWhere((a) => a.id == 4);
        expect(again.children.map((a) => a.name), ['Zoe', 'amy']);
      });

      /// #2591: a sub-album showed only as a row nested in the sidebar, so the
      /// album's own view gave no sign it held one.
      test('the showing album offers its sub-albums, in order', () async {
        final controller = quark().controller();
        await controller.loadAlbums();
        expect(controller.subAlbums, isEmpty, reason: 'All photos');

        await controller.showAlbum(4);
        expect(controller.subAlbums.map((a) => a.name), ['amy', 'Zoe']);

        await controller.setAlbumSort(AlbumSort.nameDesc);
        expect(controller.subAlbums.map((a) => a.name), ['Zoe', 'amy']);

        await controller.showAlbum(5);
        expect(controller.subAlbums, isEmpty, reason: 'a leaf album');
      });

      test('persists the choice and reorders without refetching', () async {
        final fake = quark();
        final controller = fake.controller();
        await controller.loadAlbums();
        fake.calls.clear();
        var notified = 0;
        controller.addListener(() => notified++);

        await controller.setAlbumSort(AlbumSort.oldest);

        expect(AppSettings.instance.albumSort.value, AlbumSort.oldest);
        expect(fake.calls, isEmpty);
        expect(notified, 1);

        await controller.setAlbumSort(AlbumSort.oldest);
        expect(notified, 1);
      });

      test('starts from the persisted choice', () async {
        AppSettings.instance.albumSort.value = AlbumSort.newest;
        final controller = quark().controller();
        await controller.loadAlbums();

        expect(controller.albumSort, AlbumSort.newest);
        expect(names(controller).skip(2), ['Birthdays', 'Concerts', 'trips']);
      });
    });

    test('the add-to-album picker leaves out system albums', () async {
      final controller = _FakeQuark().controller();

      final picked = await controller.fetchAlbums();

      expect(picked.map((a) => a.name), ['Trips']);
    });

    test('creating reloads the tree', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();

      await controller.createAlbum('Iceland', parentId: 1);

      expect(quark.calls, ['create(Iceland, 1)', 'listAlbums']);
      expect(controller.albums.map((a) => a.name), contains('Iceland'));
    });

    group('collections (#3570)', () {
      test('making one reloads the tree, which lists it as a collection, '
          'kept out of the add-to-album picker', () async {
        final quark = _FakeQuark();
        final controller = quark.controller();

        final id = await controller.createCollection(preset: 'screenshots');

        expect(id, 20);
        expect(quark.calls, ['collection(screenshots)', 'listAlbums']);
        expect(controller.albumById(20)!.isCollection, isTrue);
        final picked = await controller.fetchAlbums();
        expect(picked.map((a) => a.name), isNot(contains('Screenshots')));
      });

      test('rules, converting and putting back each reload the tree', () async {
        final quark = _FakeQuark();
        final controller = quark.controller();
        await controller.createCollection(preset: 'screenshots');
        quark.calls.clear();

        await controller.setCollectionRules(
          20,
          const CollectionRules(fileTypes: ['png']),
        );
        expect(await controller.collectionExclusions(20), hasLength(1));
        await controller.restoreCollectionExclusion(
          20,
          const CollectionExclusion(deviceSerial: 'sd1', relPath: 'x.png'),
        );
        await controller.convertCollection(20);

        expect(quark.calls.where((c) => !c.startsWith('listAlbums')), [
          'rules(20, {fileTypes: [png]})',
          'restore(20, sd1:x.png)',
          'convert(20)',
        ]);
        expect(quark.calls.where((c) => c == 'listAlbums'), hasLength(3));
      });
    });

    test('an auto-add rule is set, removed and read back as its log, each '
        'reloading the tree (#3568)', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.loadAlbums();
      quark.albumFiles[1] = ['camera/picked.jpg', 'auto/rose.jpg'];
      quark.calls.clear();

      await controller.setAutoAdd(
        1,
        const AutoAddRule(
          folders: [PhotoFolderRule(serial: '', path: 'auto')],
        ),
        paused: true,
      );
      final log = await controller.autoAddLog(1);
      await controller.removeAutoAdd(1);

      expect(log.map((i) => i.relPath), ['auto/rose.jpg']);
      expect(
        quark.calls.where(
          (c) => !c.startsWith('listAlbums') && !c.startsWith('items'),
        ),
        [
          'autoAdd(1, {folders: [{serial: , path: auto}]}, paused: true)',
          'removeAutoAdd(1)',
        ],
      );
      expect(quark.calls.where((c) => c == 'listAlbums'), hasLength(2));
    });

    test('a failed rename propagates', () async {
      final controller = _FakeQuark().controller();

      await expectLater(
        controller.renameAlbum(1, 'Trip'),
        throwsA(isA<ApiException>()),
      );
    });

    test('a name clash leaves the tree alone and says why', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.loadAlbums();
      quark.calls.clear();

      Object? error;
      try {
        await controller.renameAlbum(1, 'Inbox');
      } catch (e) {
        error = e;
      }

      expect(Errors.album(error, 'rename the album'), Errors.albumNameTaken);
      expect(quark.calls, isEmpty);
      expect(controller.albums.map((a) => a.name), [
        'Favorites',
        'Inbox',
        'Trips',
      ]);
    });

    test('a name is taken by a sibling, ignoring ASCII case only', () async {
      final quark = _FakeQuark()
        ..albums = [
          ..._FakeQuark().albums,
          _album(4, 'Äb'),
          PhotoAlbum(
            id: 5,
            name: 'Places',
            createdAt: DateTime(2024),
            updatedAt: DateTime(2024),
            itemCount: 0,
            children: [_album(6, 'Japan')],
          ),
        ];
      final controller = quark.controller();
      await controller.loadAlbums();

      expect(controller.albumNameTaken(' trips '), isTrue);
      // The top level is shared with the system albums.
      expect(controller.albumNameTaken('FAVORITES'), isTrue);
      expect(controller.albumNameTaken('Japan'), isFalse);
      expect(controller.albumNameTaken('japan', parentId: 5), isTrue);
      // SQLite folds ASCII case only, so the Quark allows this one.
      expect(controller.albumNameTaken('äb'), isFalse);
      // Renaming an album to another case of its own name is no clash.
      expect(controller.albumNameTaken('TRIPS', except: 1), isFalse);
    });

    test('showing an album switches the grid to its items', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      controller.selectCategory(PhotoCategory.mobile);

      await controller.showAlbum(1);

      expect(quark.calls, contains('items(1)'));
      expect(controller.selectedAlbumId, 1);
      expect(controller.selectedAlbum?.name, 'Trips');
      expect(controller.photos.map((p) => p.id), ['sd1:camera/1.jpg']);
      expect(controller.photos.single.name, '1.jpg');
      expect(controller.photoCount, 1);
      expect(controller.hasMore, isFalse);
      expect(
        controller.showsCategories,
        isFalse,
        reason: 'the categories filter the library, not an album',
      );
      expect(
        controller.thumbnailUrl('sd1:camera/1.jpg'),
        Uri.parse('https://quark.local/thumb/sd1/camera/1.jpg'),
      );
      expect((await controller.openPhotoAt(0))?.$3, 'camera/1.jpg');
    });

    test('All photos brings back the category that was showing', () async {
      final controller = _FakeQuark().controller();
      await controller.refresh();
      controller.selectCategory(PhotoCategory.mobile);
      await controller.showAlbum(1);

      await controller.showAlbum(null);

      expect(controller.selectedAlbumId, isNull);
      expect(controller.selectedCategory, PhotoCategory.mobile);
      expect(controller.showsCategories, isTrue);
      expect(controller.photos.map((p) => p.id), ['asset:dev1']);
    });

    test('a link waiting for the tree resolves once albums load', () async {
      final gate = Completer<void>();
      final quark = _FakeQuark()..albumsGate = gate.future;
      final controller = quark.controller();
      final refreshing = controller.refresh();

      await controller.showAlbumLink('7');
      await controller.showAlbumLink('trips');
      expect(controller.albumLoading, isTrue, reason: 'waits for the tree');
      expect(controller.albumLink, 'trips');
      expect(quark.calls, isNot(contains('items(1)')));

      gate.complete();
      await refreshing;

      expect(controller.selectedAlbumId, 1);
      expect(controller.albumLink, 'Trips', reason: 'the canonical spelling');
      expect(controller.photos.map((p) => p.id), ['sd1:camera/1.jpg']);
    });

    test('a failed tree load keeps the link for the next refresh', () async {
      final quark = _FakeQuark()
        ..albumsError = http.ClientException('Connection refused');
      final controller = quark.controller();
      await controller.showAlbumLink('Trips');

      await controller.refresh();

      expect(controller.albumLink, 'Trips', reason: 'the URL keeps the link');
      expect(controller.selectedAlbumId, isNull);
      expect(
        controller.albumLoading,
        isFalse,
        reason: 'no album spinner while the Quark is out of reach',
      );
      expect(quark.calls, isNot(contains('items(1)')));

      quark.albumsError = null;
      await controller.refresh();

      expect(controller.selectedAlbumId, 1);
      expect(controller.albumLink, 'Trips');
      expect(quark.calls, contains('items(1)'));
      expect(controller.photos.map((p) => p.id), ['sd1:camera/1.jpg']);
    });

    test('a link by id exposes the album name', () async {
      final controller = _FakeQuark().controller();
      await controller.refresh();

      await controller.showAlbumLink('3');

      expect(controller.selectedAlbum?.name, 'Favorites');
      expect(controller.albumLink, 'Favorites');
      expect(controller.albumLinkFor(1), 'Trips');
    });

    test('renaming the showing album changes its link', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbumLink('Trips');

      quark.albums = [_album(1, 'Voyages'), ...quark.albums.skip(1)];
      await controller.loadAlbums();

      expect(controller.selectedAlbumId, 1);
      expect(controller.albumLink, 'Voyages');
    });

    test('a link naming no album shows All photos', () async {
      final controller = _FakeQuark().controller();
      await controller.refresh();

      await controller.showAlbumLink('Nowhere');

      expect(controller.selectedAlbumId, isNull);
      expect(controller.albumLink, isNull);
      expect(controller.photoCount, 3);
    });

    test('an album missing from the tree falls back to All photos', () async {
      final controller = _FakeQuark().controller();
      await controller.refresh();

      await controller.showAlbum(42);

      expect(controller.selectedAlbumId, isNull);
      expect(controller.photoCount, 3);
    });

    test('an album that cannot be loaded says why', () async {
      final quark = _FakeQuark()..albumItemsError = const ApiException(500);
      final controller = quark.controller();
      await controller.refresh();

      await controller.showAlbum(1);

      expect(controller.albumLoading, isFalse);
      expect(controller.albumError, isA<ApiException>());
      expect(controller.quarkUnreachable, isFalse);
      expect(controller.photos, isEmpty);
    });

    test('un-starring in Favorites drops the photo from the grid', () async {
      final quark = _FakeQuark()..favorites = {'sd1:camera/0.jpg'};
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(3);
      expect(controller.photos.map((p) => p.id), ['sd1:camera/0.jpg']);

      await controller.toggleFavorite('sd1:camera/0.jpg');

      expect(controller.photos, isEmpty);
    });

    test(
      'removing from the album drops the photo and reloads the tree',
      () async {
        final quark = _FakeQuark();
        final controller = quark.controller();
        await controller.refresh();
        await controller.showAlbum(1);
        quark.calls.clear();

        await controller.removeFromSelectedAlbum('sd1:camera/1.jpg');

        expect(quark.calls, ['remove(1, camera/1.jpg)', 'listAlbums']);
        expect(controller.photos, isEmpty);
      },
    );

    test('adding photos from an album returns to that album', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);

      controller.enterSelectionMode(
        addingTo: const AlbumItem(id: 1, name: 'Trips'),
      );
      expect(controller.selectedAlbumId, isNull, reason: 'picks from library');
      controller.toggleSelection('sd1:camera/2.jpg');
      quark.calls.clear();
      await controller.addSelectedToAlbum(1);
      await pumpEventQueue();

      expect(controller.selectionMode, isFalse);
      expect(controller.selectedAlbumId, 1);
      expect(quark.calls, contains('add(1, camera/2.jpg)'));
      expect(quark.calls, contains('items(1)'));
      expect(controller.photoCount, 2);
    });

    test('a photo already in the album is not counted as added, and still '
        'ends the add (#3361)', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      // Picked from the library, not from the album's own add mode.
      controller.enterSelectionMode();
      controller.toggleSelection('sd1:camera/1.jpg');

      final outcome = await controller.addSelectedToAlbum(1);

      expect((outcome.added, outcome.alreadyIn, outcome.failed), (0, 1, 0));
      expect(controller.selectionMode, isFalse);
      expect(quark.albumFiles[1], ['camera/1.jpg']);
    });

    test('adding to an album marks the photos already in it, which cannot '
        'be picked again (#3361)', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);

      controller.enterSelectionMode(
        addingTo: const AlbumItem(id: 1, name: 'Trips'),
      );
      await pumpEventQueue();

      expect(controller.albumMemberIds, {'sd1:camera/1.jpg'});
      expect(controller.selectedIds, isEmpty);
      controller.toggleSelection('sd1:camera/1.jpg');
      expect(controller.selectedIds, isEmpty, reason: 'a member is locked');
      controller.selectAll();
      expect(controller.selectedIds, isNot(contains('sd1:camera/1.jpg')));
      expect(controller.selectedIds, contains('sd1:camera/0.jpg'));

      controller.exitSelectionMode();
      expect(controller.albumMemberIds, isEmpty);
    });

    test(
      'adding to an album not yet open asks the Quark for its members',
      () async {
        final quark = _FakeQuark();
        final controller = quark.controller();
        await controller.refresh();
        quark.calls.clear();

        controller.enterSelectionMode(
          addingTo: const AlbumItem(id: 1, name: 'Trips'),
        );
        await pumpEventQueue();

        expect(quark.calls, contains('items(1)'));
        expect(controller.albumMemberIds, {'sd1:camera/1.jpg'});
      },
    );

    test('a real add reloads the tree, so the sidebar count is the album\'s '
        '(#3361)', () async {
      final quark = _FakeQuark()..countFiles = true;
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);
      expect(controller.albumById(1)!.itemCount, 1);

      controller.enterSelectionMode(
        addingTo: const AlbumItem(id: 1, name: 'Trips'),
      );
      controller.toggleSelection('sd1:camera/2.jpg');
      await controller.addSelectedToAlbum(1);
      await pumpEventQueue();

      expect(controller.selectedAlbumId, 1);
      expect(controller.photoCount, 2);
      expect(controller.albumById(1)!.itemCount, controller.photoCount);
      expect(
        controller.albums.firstWhere((a) => a.id == 1).itemCount,
        controller.photoCount,
      );
    });

    test('a remove reloads the tree, so the sidebar count is the album\'s '
        '(#3361)', () async {
      final quark = _FakeQuark()..countFiles = true;
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);

      await controller.removeFromSelectedAlbum('sd1:camera/1.jpg');

      expect(controller.photoCount, 0);
      expect(controller.albumById(1)!.itemCount, 0);
    });

    test('a change made outside the controller reloads the tree when the '
        'page says so', () async {
      final quark = _FakeQuark()..countFiles = true;
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);
      quark.albumFiles[1]!.add('camera/2.jpg');
      quark.calls.clear();

      await controller.albumsChanged();

      expect(quark.calls, containsAll(['listAlbums', 'items(1)']));
      expect(controller.albumById(1)!.itemCount, 2);
      expect(controller.photoCount, 2);
    });

    test('canceling the add returns to the album too', () async {
      final controller = _FakeQuark().controller();
      await controller.refresh();
      await controller.showAlbum(1);
      controller.enterSelectionMode(
        addingTo: const AlbumItem(id: 1, name: 'Trips'),
      );

      controller.exitSelectionMode();
      await pumpEventQueue();

      expect(controller.selectedAlbumId, 1);
      expect(controller.photoCount, 1);
    });

    test('adding nothing stays in adding mode to try again', () async {
      final quark = _FakeQuark()..failingAdds.add('camera/2.jpg');
      final controller = quark.controller();
      await controller.refresh();
      controller.enterSelectionMode(
        addingTo: const AlbumItem(id: 1, name: 'Trips'),
      );
      controller.toggleSelection('sd1:camera/2.jpg');

      await controller.addSelectedToAlbum(1);

      expect(controller.selectionMode, isTrue);
      expect(controller.addingToAlbum?.id, 1);
      expect(controller.selectedAlbumId, isNull);
    });

    test('expansion toggles', () {
      final controller = _FakeQuark().controller();

      controller.toggleAlbumExpanded(4);
      expect(controller.expandedAlbumIds, {4});
      controller.toggleAlbumExpanded(4);
      expect(controller.expandedAlbumIds, isEmpty);
    });

    test('folding the whole section keeps the selection, the sort, the open '
        'branches and the photos, and survives a refresh (#3112)', () async {
      final controller = _FakeQuark().controller();
      await controller.refresh();
      controller.toggleAlbumExpanded(4);
      await controller.setAlbumSort(AlbumSort.nameDesc);
      final photos = controller.photos.map((p) => p.id).toList();
      final albums = controller.albums.map((a) => a.id).toList();
      expect(controller.albumsSectionExpanded, isTrue);

      controller.toggleAlbumsSectionExpanded();
      await controller.refresh();

      expect(controller.albumsSectionExpanded, isFalse);
      expect(controller.expandedAlbumIds, {4});
      expect(controller.albumSort, AlbumSort.nameDesc);
      expect(controller.albums.map((a) => a.id), albums);
      expect(controller.photos.map((p) => p.id), photos);

      controller.toggleAlbumsSectionExpanded();
      expect(controller.albumsSectionExpanded, isTrue);
      expect(controller.expandedAlbumIds, {4});
    });
  });

  group('uploads', () {
    test('the destination is the device the picker answers', () async {
      final offered = <String>[];
      final serial = await _FakeQuark().controller().uploadSerial(
        pick: (targets, initial, _) async {
          offered.addAll(targets.map((t) => t.serial));
          return initial;
        },
      );

      // The drive that is not enabled is shown, and is not where it starts.
      expect(offered, ['a', 'b']);
      expect(serial, 'a');
    });

    // #3194: Upload offers a choice of device only when there is one.
    test('a choice of device follows the devices listed at refresh', () async {
      final controller = _FakeQuark().controller();
      expect(controller.canChooseUploadDevice, isFalse);

      await controller.refresh();
      await pumpEventQueue();

      // Two listed, one of them not enabled: still a choice, which the
      // sheet shows with what enables it.
      expect(controller.canChooseUploadDevice, isTrue);
    });

    test('one listed device offers no choice', () async {
      final controller = (_FakeQuark()..devices = [_device('a')]).controller();

      await controller.refresh();
      await pumpEventQueue();

      expect(controller.canChooseUploadDevice, isFalse);
    });

    // #3192: this used to upload to built-in storage.
    test('devices that cannot be listed stop the upload', () async {
      final controller = PhotosController(
        listDevices: () async => throw const ApiException(500),
      );

      await expectLater(
        controller.uploadSerial(pick: (_, _, _) async => fail('asked')),
        throwsA(isA<ApiException>()),
      );
    });

    test('without an album, uploads and adds nothing', () async {
      final quark = _FakeQuark()..landedPaths = ['a.jpg'];

      final outcome = await quark.controller().uploadPhotos([_picked('a.jpg')]);

      expect(outcome, isNull);
      expect(quark.calls, ['upload(1, null, keepBoth: true)']);
    });

    test('adds each photo to the album where it landed (#2240)', () async {
      final quark = _FakeQuark()
        ..landedPaths = ['IMG_1.jpg', 'IMG_1_(1).jpg', 'b.jpg']
        ..failingAdds.add('b.jpg');

      final outcome = await quark.controller().uploadPhotos(
        [_picked('IMG_1.jpg'), _picked('IMG_1.jpg'), _picked('b.jpg')],
        serial: 'a',
        albumId: 1,
      );

      expect(quark.calls, [
        'upload(3, a, keepBoth: true)',
        'add(1, IMG_1.jpg)',
        'add(1, IMG_1_(1).jpg)',
      ]);
      expect((outcome!.added, outcome.failed), (2, 1));
      expect(outcome.error, isA<ApiException>());
    });

    test('a photo the Quark reported no path for counts as failed', () async {
      final quark = _FakeQuark();

      final outcome = await quark.controller().uploadPhotos([
        _picked('a.jpg'),
      ], albumId: 1);

      expect((outcome!.added, outcome.failed), (0, 1));
    });

    group('client-rendered thumbnails (#2379)', () {
      final thumbnail = Uint8List.fromList([9]);

      Future<List<String>> Function(
        String,
        List<http.MultipartFile>, {
        String? serial,
        bool overwrite,
        bool keepBoth,
      })
      recorder(List<String> parts) =>
          (path, files, {serial, overwrite = false, keepBoth = false}) async {
            parts.addAll([for (final f in files) '${f.field}:${f.filename}']);
            return const <String>[];
          };

      test('a picked photo carries its thumbnail after it', () async {
        final parts = <String>[];
        final controller = PhotosController(
          isWeb: true,
          uploadFiles: recorder(parts),
          renderFromBytes: (name, bytes) async =>
              name == 'a.heic' ? thumbnail : null,
        );

        await controller.uploadPhotos([_picked('a.heic'), _picked('b.png')]);

        expect(parts, ['files:a.heic', 'thumbnail:a.heic', 'files:b.png']);
      });

      test('a picked HEIC carries its preview after its thumbnail', () async {
        final parts = <String>[];
        final controller = PhotosController(
          isWeb: true,
          uploadFiles: recorder(parts),
          renderFromBytes: (name, bytes) async => thumbnail,
          renderPreviewBytes: (name, bytes) async =>
              name == 'a.heic' ? thumbnail : null,
        );

        await controller.uploadPhotos([_picked('a.heic'), _picked('b.png')]);

        expect(parts, [
          'files:a.heic',
          'thumbnail:a.heic',
          'preview:a.heic',
          'files:b.png',
          'thumbnail:b.png',
        ]);
      });

      test('a photo picked by path on a phone carries its thumbnail', () async {
        final parts = <String>[];
        final rendered = <String>[];
        final controller = PhotosController(
          isWeb: false,
          uploadFiles: recorder(parts),
          renderFromPath: (name, path) async {
            rendered.add(path);
            return thumbnail;
          },
        );

        final dir = Directory.systemTemp.createTempSync('picked');
        addTearDown(() => dir.deleteSync(recursive: true));
        final file = File('${dir.path}/a.heic')..writeAsBytesSync([1, 2]);

        await controller.uploadPhotos([_PickedAt('a.heic', file.path)]);

        expect(parts, ['files:a.heic', 'thumbnail:a.heic']);
        expect(rendered, hasLength(1));
      });

      test('a dropped photo carries its thumbnail after it', () async {
        final parts = <String>[];
        final controller = PhotosController(
          readDroppedFile: (file) async => Uint8List.fromList([1]),
          uploadFiles: recorder(parts),
          renderDroppedFile: (file) async => thumbnail,
        );
        final (:photos, notPhotos: _) = controller.sortDroppedFiles([
          DropItemFile.fromData(Uint8List.fromList([1]), path: 'a.jpg'),
        ]);

        await controller.uploadDroppedPhotos(photos);

        expect(parts, ['files:a.jpg', 'thumbnail:a.jpg']);
      });
    });

    group('a drop (#2214)', () {
      DropItemFile file(String name) =>
          DropItemFile.fromData(Uint8List.fromList([1]), path: name);

      test('keeps the photos, walking into folders, and counts the rest', () {
        final (:photos, :notPhotos) = PhotosController().sortDroppedFiles([
          file('IMG_1234.jpg'),
          file('notes.txt'),
          DropItemDirectory('/trip', [
            file('RAW_1.CR2'),
            file('clip.mp4'),
            file('logo.svg'),
          ], name: 'trip'),
        ]);

        expect(photos.map((p) => p.name), ['IMG_1234.jpg', 'RAW_1.CR2']);
        expect(notPhotos, 3);
      });

      test('uploads one request a photo to the library root, keeping both '
          'on a clash', () async {
        final requests = <String>[];
        final controller = PhotosController(
          readDroppedFile: (file) async => Uint8List.fromList([1, 2, 3]),
          uploadFiles:
              (
                path,
                files, {
                serial,
                overwrite = false,
                keepBoth = false,
              }) async {
                requests.add(
                  '$path/${files.map((f) => f.filename).join(',')} '
                  'serial=$serial keepBoth=$keepBoth',
                );
                return const <String>[];
              },
        );
        final (:photos, notPhotos: _) = controller.sortDroppedFiles([
          file('a.jpg'),
          file('b.png'),
        ]);

        final uploaded = await controller.uploadDroppedPhotos(
          photos,
          serial: 'sd1',
        );

        expect(uploaded, 2);
        expect(requests, [
          '/a.jpg serial=sd1 keepBoth=true',
          '/b.png serial=sd1 keepBoth=true',
        ]);
        expect(controller.isUploading, isFalse);
      });

      test('skips a photo that reads empty and passes a failure on', () async {
        final sent = <String?>[];
        final controller = PhotosController(
          readDroppedFile: (file) async =>
              file.name == 'empty.jpg' ? Uint8List(0) : Uint8List(1),
          uploadFiles:
              (
                path,
                files, {
                serial,
                overwrite = false,
                keepBoth = false,
              }) async {
                sent.add(files.single.filename);
                if (files.single.filename == 'full.jpg') {
                  throw const ApiException(507);
                }
                return const <String>[];
              },
        );
        final (:photos, notPhotos: _) = controller.sortDroppedFiles([
          file('empty.jpg'),
          file('ok.jpg'),
          file('full.jpg'),
          file('never.jpg'),
        ]);

        await expectLater(
          controller.uploadDroppedPhotos(photos),
          throwsA(isA<ApiException>()),
        );
        expect(sent, ['ok.jpg', 'full.jpg']);
        expect(controller.isUploading, isFalse);
      });
    });
  });

  group('viewer', () {
    test('loads through the cache and prefetches Quark photos only', () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.refresh();

      await controller.prefetchPhotoAt(1);
      final (bytes, name, relPath, serial) = await controller.loadPhotoAt(1);

      expect(bytes, isNotNull);
      expect((name, relPath, serial), ('1.jpg', 'camera/1.jpg', 'sd1'));
      expect(quark.calls.where((c) => c.startsWith('download')), [
        'download(camera/1.jpg)',
      ]);
      expect(await controller.loadPhotoAt(99), (null, '', null, null));
    });

    test('a failed load reaches the caller unchanged', () async {
      final controller = PhotosController(
        isWeb: true,
        activeHost: () => 'h',
        listAlbums: ({bool tree = false}) async => [],
        listFavoriteKeys: () async => {},
        getRecentPhotos:
            ({
              int offset = 0,
              int limit = 50,
              PhotoSortField sort = PhotoSortField.added,
              PhotoSortOrder order = PhotoSortOrder.desc,
              PhotoFilter filter = PhotoFilter.none,
            }) async => wire.PaginatedPhotosResponse(
              photos: const [],
              total: 0,
              offset: offset,
              limit: limit,
            ),
        getPhotos:
            ({
              int offset = 0,
              int limit = 50,
              String? serial,
              PhotoSortField sort = PhotoSortField.added,
              PhotoSortOrder order = PhotoSortOrder.desc,
              PhotoFilter filter = PhotoFilter.none,
            }) async => wire.PaginatedPhotosResponse(
              photos: [
                if (filter.q.trim().isEmpty)
                  const wire.PhotoItem(
                    relPath: '404.jpg',
                    fileName: '404.jpg',
                    size: 1,
                    mtime: 0,
                    serial: '',
                  ),
              ],
              total: 1,
              offset: 0,
              limit: 50,
            ),
        downloadFileBytes: (path, {String? serial, String? fileName}) async =>
            throw const ApiException(404),
      );
      await controller.refresh();

      await expectLater(
        controller.loadPhotoAt(0),
        throwsA(isA<ApiException>()),
      );
    });

    test('maps thumbnails to Quark photos and assets to device ones', () async {
      final controller = _FakeQuark().controller();
      await controller.refresh();

      expect(
        controller.thumbnailUrl('sd1:camera/0.jpg'),
        Uri.parse('https://quark.local/thumb/sd1/camera/0.jpg'),
      );
      expect(controller.assetFor('sd1:camera/0.jpg'), isNull);
      expect(controller.thumbnailUrl('asset:dev1'), isNull);
      expect(controller.assetFor('asset:dev1')?.id, 'dev1');
    });
  });

  group('search (#2059)', () {
    List<String> names(PhotosController controller) => [
      for (final photo in controller.photos) photo.name,
    ];

    test('finds photos by name past the loaded page', () async {
      final quark = _FakeQuark(total: 120);
      final controller = quark.controller()
        ..selectCategory(PhotoCategory.quark);
      await controller.refresh();

      controller.setSearchQuery(' 11 ');
      // What is loaded narrows at once, while the Quark is asked.
      expect(controller.searchQuery, '11');
      expect(names(controller), ['11.jpg']);
      expect(controller.isSearching, isTrue);

      await pumpEventQueue();
      expect(controller.isSearching, isFalse);
      expect(controller.searchError, isNull);
      expect(names(controller), hasLength(11));
      expect(names(controller), containsAll(['11.jpg', '110.jpg', '119.jpg']));
      expect(names(controller), isNot(contains('notes-11.txt')));
      // Eleven matches fit in the first page the photos list returns.
      expect(controller.hasMore, isFalse);
      expect(quark.calls, contains('getPhotos(0, q: 11)'));
      expect(quark.calls.where((call) => call.startsWith('search(')), isEmpty);
      expect(
        controller.thumbnailUrl('sd1:camera/119.jpg'),
        Uri.parse('https://quark.local/thumb/sd1/camera/119.jpg'),
      );
    });

    test('clearing the query brings the library back', () async {
      final quark = _FakeQuark(total: 120);
      final controller = quark.controller()
        ..selectCategory(PhotoCategory.quark);
      await controller.refresh();
      controller.setSearchQuery('11');
      await pumpEventQueue();

      controller.setSearchQuery('');

      expect(controller.isSearching, isFalse);
      // The whole library, laid out again (#4494).
      expect(controller.photos, hasLength(120));
    });

    test('asks the Quark once for a burst of typing', () async {
      final quark = _FakeQuark(total: 120);
      final controller = quark.controller();
      await controller.refresh();

      controller
        ..setSearchQuery('1')
        ..setSearchQuery('11')
        ..setSearchQuery('119');
      await pumpEventQueue();

      expect(quark.calls.where((call) => call.contains('q:')), [
        'getPhotos(0, q: 119)',
      ]);
      expect(quark.calls.where((call) => call.startsWith('search(')), isEmpty);
    });

    test(
      'loads a second page when a search exceeds one page (#3523)',
      () async {
        final quark = _FakeQuark(total: 70);
        final controller = quark.controller()
          ..selectCategory(PhotoCategory.quark);
        await controller.refresh();
        quark.calls.clear();

        controller.setSearchQuery('jpg');
        await pumpEventQueue();

        // The first page is on screen before the rest is asked for.
        expect(controller.photos, hasLength(PhotosController.pageSize));
        expect(controller.hasMore, isTrue);
        expect(controller.photoTotal, 70);
        expect(quark.calls, ['getPhotos(0, q: jpg)']);

        await controller.loadMoreQuarkPhotos();

        expect(controller.photos, hasLength(70));
        expect(controller.hasMore, isFalse);
        expect(controller.photoTotal, 70);
        expect(quark.calls, ['getPhotos(0, q: jpg)', 'getPhotos(50, q: jpg)']);

        await controller.loadMoreQuarkPhotos();
        expect(quark.calls, hasLength(2));
      },
    );

    test('pages a 600-match search past 500 (#3523)', () async {
      final quark = _FakeQuark(total: 600);
      final controller = quark.controller()
        ..selectCategory(PhotoCategory.quark);
      await controller.refresh();
      quark.calls.clear();

      controller.setSearchQuery('jpg');
      await pumpEventQueue();

      expect(controller.photos, hasLength(PhotosController.pageSize));
      expect(controller.hasMore, isTrue);
      expect(controller.photoTotal, 600);

      while (controller.photos.length <= 500 && controller.hasMore) {
        await controller.loadMoreQuarkPhotos();
      }

      expect(controller.photos.length, greaterThan(500));
      expect(controller.hasMore, isTrue);
      expect(quark.calls, contains('getPhotos(500, q: jpg)'));
      expect(quark.calls.where((call) => call.startsWith('search(')), isEmpty);

      while (controller.hasMore) {
        await controller.loadMoreQuarkPhotos();
      }

      expect(controller.photos, hasLength(600));
      expect(controller.hasMore, isFalse);
      expect(quark.calls.where((call) => call.contains('q:')), [
        for (var offset = 0; offset < 600; offset += PhotosController.pageSize)
          'getPhotos($offset, q: jpg)',
      ]);
    });

    test('orders the matches by the chosen sort', () async {
      final quark = _FakeQuark(total: 120)..mtimeOf = (i) => 1000 - i;
      final controller = quark.controller()
        ..selectCategory(PhotoCategory.quark);
      await controller.setSort(PhotoSortField.added, PhotoSortOrder.asc);

      controller.setSearchQuery('11');
      await pumpEventQueue();
      expect(names(controller).first, '119.jpg');
      expect(quark.lastPhotosSort, PhotoSortField.added);
      expect(quark.lastPhotosOrder, PhotoSortOrder.asc);

      await controller.setSort(PhotoSortField.name, PhotoSortOrder.asc);
      expect(names(controller).take(3), ['11.jpg', '110.jpg', '111.jpg']);
      expect(quark.lastPhotosSort, PhotoSortField.name);
      expect(quark.lastPhotosOrder, PhotoSortOrder.asc);
      expect(quark.calls.where((call) => call.startsWith('search(')), isEmpty);
    });

    test('narrows favorites and device photos too', () async {
      final quark = _FakeQuark(total: 120)
        ..favorites = {'sd1:camera/119.jpg', 'sd1:camera/2.jpg'};
      final controller = quark.controller();
      await controller.refresh();

      controller.setSearchQuery('11');
      await pumpEventQueue();

      await controller.selectCategory(PhotoCategory.favorites);
      expect(names(controller), ['119.jpg']);
      await controller.selectCategory(PhotoCategory.mobile);
      expect(controller.photos, isEmpty);
    });

    test('filters the album that is showing', () async {
      final quark = _FakeQuark()
        ..albumFiles = {
          1: ['camera/1.jpg', 'trips/Beach.JPG'],
        };
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);

      controller.setSearchQuery('beach');
      await pumpEventQueue();

      expect(names(controller), ['Beach.JPG']);
    });

    test('an album search asks the Quark, which matches captions', () async {
      final quark = _FakeQuark()
        ..albumFiles = {
          1: ['camera/1.jpg', 'camera/2.jpg', 'trips/garden.jpg'],
        }
        ..captions = {'camera/2.jpg': "Grandma's 90th, back garden"};
      final controller = quark.controller();
      await controller.refresh();
      await controller.showAlbum(1);

      controller.setSearchQuery('Garden');
      // By name at once, while the Quark is asked.
      expect(names(controller), ['garden.jpg']);
      await Future<void>.delayed(Duration.zero);
      await pumpEventQueue();

      expect(quark.lastAlbumItemsFilter?.q, 'Garden');
      expect(names(controller), unorderedEquals(['2.jpg', 'garden.jpg']));

      controller.setSearchQuery('');
      await Future<void>.delayed(Duration.zero);
      await pumpEventQueue();
      expect(names(controller), hasLength(3));
    });

    test(
      'a failed library search leaves an album and the device alone',
      () async {
        final quark = _FakeQuark()
          ..searchError = const ApiException(500)
          ..albumFiles = {
            1: ['camera/1.jpg'],
          };
        final controller = quark.controller();
        await controller.refresh();

        controller.setSearchQuery('zz');
        controller.selectCategory(PhotoCategory.mobile);
        // Nothing here waits on the Quark, so nothing spins or fails.
        expect(controller.isSearching, isFalse);
        await pumpEventQueue();
        expect(controller.searchError, isNull);

        controller.selectCategory(PhotoCategory.all);
        expect(controller.searchError, isA<ApiException>());
        await controller.showAlbum(1);
        expect(controller.searchError, isNull);
      },
    );

    test('reports a search the Quark could not answer', () async {
      final quark = _FakeQuark(total: 120)
        ..searchError = const ApiException(500);
      final controller = quark.controller();
      await controller.refresh();

      controller.setSearchQuery('11');
      await pumpEventQueue();

      expect(controller.isSearching, isFalse);
      expect(controller.searchError, isA<ApiException>());
      controller.setSearchQuery('');
      expect(controller.searchError, isNull);
    });

    test(
      'a refresh searches again and keeps the matches if it fails',
      () async {
        final quark = _FakeQuark(total: 120);
        final controller = quark.controller()
          ..selectCategory(PhotoCategory.quark);
        await controller.refresh();
        controller.setSearchQuery('11');
        await pumpEventQueue();

        quark.total = 111;
        await controller.refresh();
        expect(names(controller), hasLength(2));

        quark.searchError = const ApiException(500);
        await controller.refresh();
        expect(names(controller), hasLength(2));
        expect(controller.searchError, isNull);
      },
    );

    test(
      'asks the photos list even when no files search is injected',
      () async {
        final quark = _FakeQuark(total: 120);
        final calls = <String>[];
        final controller = PhotosController(
          isWeb: true,
          listCache: quark.listCache,
          albumsCache: quark.albumsCache,
          activeHost: () => quark.host,
          searchDelay: Duration.zero,
          getRecentPhotos:
              ({
                int offset = 0,
                int limit = 50,
                PhotoSortField sort = PhotoSortField.added,
                PhotoSortOrder order = PhotoSortOrder.desc,
                PhotoFilter filter = PhotoFilter.none,
              }) async => wire.PaginatedPhotosResponse(
                photos: const [],
                total: 0,
                offset: offset,
                limit: limit,
              ),
          getPhotos:
              ({
                int offset = 0,
                int limit = 50,
                String? serial,
                PhotoSortField sort = PhotoSortField.added,
                PhotoSortOrder order = PhotoSortOrder.desc,
                PhotoFilter filter = PhotoFilter.none,
              }) async {
                final query = filter.q.trim();
                calls.add(query.isEmpty ? 'library' : 'q=$query');
                final photos = [
                  for (var i = 0; i < 3; i++)
                    if (query.isEmpty || '$i.jpg'.contains(query))
                      _wirePhoto(i),
                ];
                return wire.PaginatedPhotosResponse(
                  photos: photos,
                  total: query.isEmpty ? 3 : photos.length,
                  offset: 0,
                  limit: 50,
                );
              },
          listFavoriteKeys: () async => {},
          listAlbums: ({bool tree = false}) async => [],
          searchFiles: null,
        );
        await controller.refresh();

        controller.setSearchQuery('2');

        // What is loaded narrows at once, while the photos list is asked.
        expect(controller.isSearching, isTrue);
        expect(names(controller), ['2.jpg']);

        await pumpEventQueue();
        expect(controller.isSearching, isFalse);
        expect(names(controller), ['2.jpg']);
        expect(calls, contains('q=2'));
      },
    );

    test(
      'searches Recently added server-side with pagination when > 50 recent photos match',
      () async {
        final quark = _FakeQuark(total: 200);
        final recentPhotos = [
          for (var i = 0; i < 120; i++)
            i.isEven ? 'recent_beach_$i.jpg' : 'recent_other_$i.jpg',
        ];
        final recentCalls = <String>[];
        final librarySearchCalls = <String>[];
        final controller = PhotosController(
          isWeb: true,
          listCache: quark.listCache,
          albumsCache: quark.albumsCache,
          activeHost: () => quark.host,
          searchDelay: Duration.zero,
          listAlbums: ({bool tree = false}) async => const [],
          listFavoriteKeys: () async => <String>{},
          getPhotos:
              ({
                int offset = 0,
                int limit = 50,
                String? serial,
                PhotoSortField sort = PhotoSortField.added,
                PhotoSortOrder order = PhotoSortOrder.desc,
                PhotoFilter filter = PhotoFilter.none,
              }) async {
                final query = filter.q.trim();
                if (query.isNotEmpty) {
                  librarySearchCalls.add('getPhotos($offset, q: $query)');
                }
                final library = [
                  for (var i = 0; i < 10; i++) 'old_beach_$i.jpg',
                ];
                final filtered = query.isEmpty
                    ? library
                    : [
                        for (final name in library)
                          if (name.contains(query)) name,
                      ];
                final start = offset.clamp(0, filtered.length);
                final end = (start + limit).clamp(start, filtered.length);
                return wire.PaginatedPhotosResponse(
                  photos: [
                    for (final name in filtered.sublist(start, end))
                      wire.PhotoItem(
                        relPath: 'camera/$name',
                        fileName: name,
                        size: 1,
                        mtime: 0,
                        serial: 'sd1',
                      ),
                  ],
                  total: filtered.length,
                  offset: start,
                  limit: limit,
                );
              },
          getRecentPhotos:
              ({
                int offset = 0,
                int limit = 50,
                PhotoSortField sort = PhotoSortField.added,
                PhotoSortOrder order = PhotoSortOrder.desc,
                PhotoFilter filter = PhotoFilter.none,
              }) async {
                final query = filter.q.trim();
                recentCalls.add(
                  query.isEmpty
                      ? 'recent($offset)'
                      : 'recent($offset, q: $query)',
                );
                final filtered = query.isEmpty
                    ? recentPhotos
                    : [
                        for (final name in recentPhotos)
                          if (name.contains(query)) name,
                      ];
                final start = offset.clamp(0, filtered.length);
                final end = (start + limit).clamp(start, filtered.length);
                return wire.PaginatedPhotosResponse(
                  photos: [
                    for (final name in filtered.sublist(start, end))
                      wire.PhotoItem(
                        relPath: 'recent/$name',
                        fileName: name,
                        size: 1,
                        mtime: 0,
                        serial: 'sd1',
                      ),
                  ],
                  total: filtered.length,
                  offset: start,
                  limit: limit,
                );
              },
        );
        await controller.refresh();
        controller.showSmartAlbum(SmartAlbum.recentlyAdded);
        recentCalls.clear();
        librarySearchCalls.clear();

        // 60 recent photos match 'beach' (even indices 0..118), so page 1 has
        // 50 and page 2 has 10.
        controller.setSearchQuery('beach');
        await pumpEventQueue();

        expect(librarySearchCalls, isEmpty);
        expect(recentCalls, ['recent(0, q: beach)']);
        expect(controller.photoCount, PhotosController.pageSize);
        expect(controller.photoTotal, 60);
        expect(controller.hasMore, isTrue);
        expect(
          names(controller).every((name) => name.startsWith('recent_beach_')),
          isTrue,
        );

        await controller.loadMoreQuarkPhotos();

        expect(librarySearchCalls, isEmpty);
        expect(recentCalls, ['recent(0, q: beach)', 'recent(50, q: beach)']);
        expect(controller.photoCount, 60);
        expect(controller.photoTotal, 60);
        expect(controller.hasMore, isFalse);

        // Switching back to All photos searches the library instead of keeping
        // the Recently added search results.
        controller.showSmartAlbum(null);
        await pumpEventQueue();
        expect(librarySearchCalls, ['getPhotos(0, q: beach)']);
        expect(controller.photoCount, 10);
        expect(
          names(controller).every((name) => name.startsWith('old_beach_')),
          isTrue,
        );
      },
    );
  });

  group('recently deleted smart album', () {
    test(
      'excludes Recently deleted from isFolderFiltered and loadMoreQuarkPhotos',
      () async {
        final quark = _FakeQuark(total: 120);
        final controller = PhotosController(
          isWeb: true,
          listCache: quark.listCache,
          albumsCache: quark.albumsCache,
          activeHost: () => quark.host,
          searchDelay: Duration.zero,
          listAlbums: ({bool tree = false}) async => const [],
          listFavoriteKeys: () async => <String>{},
          getPhotos:
              ({
                int offset = 0,
                int limit = 50,
                String? serial,
                PhotoSortField sort = PhotoSortField.added,
                PhotoSortOrder order = PhotoSortOrder.desc,
                PhotoFilter filter = PhotoFilter.none,
              }) async {
                quark.calls.add('getPhotos($offset)');
                return wire.PaginatedPhotosResponse(
                  photos: [
                    for (var i = offset; i < offset + 50; i++) _wirePhoto(i),
                  ],
                  total: 120,
                  offset: offset,
                  limit: limit,
                  folderFilter: true,
                );
              },
          getPhotoTimeline:
              ({
                PhotoSortField sort = PhotoSortField.added,
                PhotoSortOrder order = PhotoSortOrder.desc,
                PhotoFilter filter = PhotoFilter.none,
              }) async => const PhotoTimelineResponse(months: [], total: 120),
          getRecentPhotos:
              ({
                int offset = 0,
                int limit = 50,
                PhotoSortField sort = PhotoSortField.added,
                PhotoSortOrder order = PhotoSortOrder.desc,
                PhotoFilter filter = PhotoFilter.none,
              }) async => wire.PaginatedPhotosResponse(
                photos: const [],
                total: 0,
                offset: offset,
                limit: limit,
              ),
        );
        await controller.refresh();
        controller.setSearchQuery('0');
        await pumpEventQueue();
        expect(controller.isFolderFiltered, isTrue);
        expect(controller.hasMore, isTrue);

        controller.showSmartAlbum(SmartAlbum.recentlyDeleted);
        expect(controller.isFolderFiltered, isFalse);
        expect(controller.hasMore, isFalse);
        expect(controller.showsTimeline, isFalse);

        quark.calls.clear();
        await controller.loadMoreQuarkPhotos();
        expect(quark.calls, isEmpty);
      },
    );
  });
}
