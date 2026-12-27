import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:photo_manager/photo_manager.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/photo_bytes_cache.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/models/collection_rules.dart';
import 'package:quark/models/download_strip.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_media_type_counts.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/photo_timeline.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/services/client_thumbnails.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/listing_snapshot_store.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Builds a wire [wire.PhotoItem] for index [i] with optional metadata.
wire.PhotoItem fakeWirePhoto(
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

/// Builds a [PhotoAlbum] for tests.
PhotoAlbum fakePhotoAlbum(
  int id,
  String name, {
  String? smartType,
  int count = 0,
}) => PhotoAlbum(
  id: id,
  name: name,
  smartType: smartType,
  createdAt: DateTime(2024),
  updatedAt: DateTime(2024),
  itemCount: count,
);

/// Builds a [StorageDevice] for tests.
StorageDevice fakeStorageDevice(String serial, {bool enabled = true}) =>
    StorageDevice(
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

/// Returns the file names of the photos currently shown by [controller].
List<String> photoNames(PhotosController controller) => [
  for (final photo in controller.photos) photo.name,
];

/// Returns the ids of the photos currently shown by [controller].
List<String> photoIds(PhotosController controller) => [
  for (final photo in controller.photos) photo.id,
];

/// An in-memory Quark backend for [PhotosController] tests.
///
/// Serves [total] indexed photos (or explicit [libraryNames] / [sharedPhotos]),
/// paginated [recentPhotos], optional [mediaKinds] counts/filtering, and
/// shared-library moves, recording every call in [calls].
class FakePhotosQuark {
  /// Creates a fake Quark holding [total] indexed photos by default.
  FakePhotosQuark({
    this.total = 3,
    this.isWeb = false,
    this.countDevices = true,
    this.searchDelay = Duration.zero,
    this.pendingDatesDelay = Duration.zero,
    this.libraryNames,
    this.libraryDir = 'camera',
    this.recentPhotos = const [],
    this.recentDir = 'camera',
    this.mediaKinds,
    this.mediaTypeCounts = const PhotoMediaTypeCounts(),
    this.sharedPhotos,
    this.sharedRoot = 'groups/everyone/Shared library',
    this.sharedLibrary,
    List<PhotoAlbum>? albums,
    this.defaultSerial = 'sd1',
  }) : albums =
           albums ??
           [
             fakePhotoAlbum(1, 'Trips'),
             fakePhotoAlbum(2, 'Inbox', smartType: 'inbox'),
             fakePhotoAlbum(3, 'Favorites', smartType: 'favorites'),
           ];

  int total;
  bool isWeb;
  bool countDevices;
  Duration searchDelay;
  Duration pendingDatesDelay;
  String? host = 'https://quark.local';

  /// Default serial attached to named/shared photos.
  String defaultSerial;

  /// Explicit library file names. When set, replaces indexed `0..total-1`.
  List<String>? libraryNames;

  /// Relative directory prefix for [libraryNames].
  String libraryDir;

  /// Photos returned by `getRecentPhotos`.
  List<String> recentPhotos;

  /// Relative directory prefix for [recentPhotos].
  String recentDir;

  /// Error thrown by `getRecentPhotos`, when set.
  Object? recentError;

  /// Every call made to `getRecentPhotos`, as `recent(offset)` or
  /// `recent(offset, q: query)`.
  final List<String> recentCalls = [];

  /// Sort field from the most recent `getRecentPhotos` call.
  PhotoSortField? lastRecentSort;

  /// Optional map from filename to media types for `kind=` filtering.
  Map<String, Set<PhotoMediaType>>? mediaKinds;

  /// Counts returned by `getMediaTypeCounts`.
  PhotoMediaTypeCounts mediaTypeCounts;

  /// Number of times `getMediaTypeCounts` was called.
  int mediaTypeCountCalls = 0;

  /// Every filter passed to `getPhotos`, in order.
  final List<PhotoFilter> askedPhotosFilters = [];

  /// Every filter passed to `getPhotoTimeline`, in order.
  final List<PhotoFilter> askedTimelineFilters = [];

  /// Optional shared library photos; setting this or [sharedLibrary] enables
  /// shared-library listing and moves.
  List<String>? sharedPhotos;

  /// Root path prefix for shared-library items.
  String sharedRoot;

  /// Shared library metadata returned by `getSharedLibrary`.
  SharedLibrary? sharedLibrary;

  /// Error thrown by `getSharedLibrary`, when set.
  Object? sharedLibraryError;

  /// Reasons for skipping shared-library moves, keyed by `relPath`.
  final Map<String, String> sharedSkips = {};

  /// When true, `getPhotos` ignores [limit] and returns all matching items.
  bool wholeListing = false;

  /// Every shared-library move request, in order.
  final List<({bool add, List<String> paths})> sharedMoves = [];

  /// The location choice each download was given (#4496), and whether the
  /// Quark answers that the location stayed.
  final strips = <DownloadStrip?>[];
  bool keepsLocation = false;

  /// The storage devices the Quark lists.
  List<StorageDevice> devices = [
    fakeStorageDevice('a'),
    fakeStorageDevice('b', enabled: false),
  ];

  Object? photosError;

  /// Optional per-filter error hook for `getPhotos`.
  Object? Function(PhotoFilter filter)? photosErrorFor;

  /// Error thrown by `downloadFileBytes`, when set.
  Object? downloadError;

  Object? favoriteError;
  Set<String> favorites = {};

  /// The photos carrying each tag, by tag id (#3567).
  Map<int, Set<int>> tagged = {};

  /// Photos hidden by archive/private or deletion in tests.
  final Set<String> hidden = {};

  /// Whether `deleteFile` and `deleteFiles` hide deleted photos from listings.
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

  /// Albums returned by `listAlbums`.
  List<PhotoAlbum> albums;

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

  /// Overrides the device assets returned by `loadDeviceAssets`.
  List<AssetEntity> deviceAssets = [
    AssetEntity(id: 'dev1', typeInt: 1, width: 1, height: 1),
  ];

  /// Optional override for how many photos `getPhotos` returns for `offset`.
  int? Function(int offset)? pageLengthOverride;

  /// Optional override for the total `getPhotos` reports for `offset`.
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

  /// The sort/order the last `getPhotos` and `listAlbumItems` calls were asked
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

  /// The signed-in account, and the folder each upload was sent to (#5140).
  bool isAdmin = true;
  String? username;
  final uploadPaths = <String>[];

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

  bool get _hasSharedMode => sharedLibrary != null || sharedPhotos != null;

  /// Convenience [controller] instance for tests sharing one controller.
  late final PhotosController defaultController = controller();

  /// Refreshes [defaultController] and pumps the event queue.
  Future<PhotosController> loaded() async {
    await defaultController.refresh();
    await pumpEventQueue();
    return defaultController;
  }

  /// Creates a [PhotosController] wired to this fake Quark.
  PhotosController controller({
    bool? isWeb,
    bool? countDevices,
    Duration? searchDelay,
    Duration? pendingDatesDelay,
    List<PhotoAlbum>? albumsOverride,
    Future<wire.PaginatedPhotosResponse> Function({
      int offset,
      int limit,
      String? serial,
      PhotoSortField sort,
      PhotoSortOrder order,
      PhotoFilter filter,
    })?
    getPhotos,
    Future<PhotoTimelineResponse> Function({
      PhotoSortField sort,
      PhotoSortOrder order,
      PhotoFilter filter,
    })?
    getPhotoTimeline,
    Future<List<StorageDevice>> Function()? listDevices,
    Future<List<String>> Function(
      String uploadPath,
      List<http.MultipartFile> files, {
      String? serial,
      bool overwrite,
      bool keepBoth,
    })?
    uploadFiles,
    Future<Uint8List?> Function(DropItemFile file)? readDroppedFile,
    Future<Uint8List?> Function(String name, Uint8List bytes)? renderFromBytes,
    Future<Uint8List?> Function(String name, Uint8List bytes)?
    renderPreviewBytes,
    Future<Uint8List?> Function(String name, String path)? renderFromPath,
    Future<Uint8List?> Function(DropItemFile file)? renderDroppedFile,
    bool useSharedCache = false,
  }) => PhotosController(
    isWeb: isWeb ?? this.isWeb,
    countDevices: countDevices ?? this.countDevices,
    isAdmin: () => isAdmin,
    currentUsername: () => username,
    listCache: useSharedCache ? PhotosListCache.instance : listCache,
    albumsCache: useSharedCache ? AlbumsCache.instance : albumsCache,
    activeHost: () => host,
    searchDelay: searchDelay ?? this.searchDelay,
    pendingDatesDelay: pendingDatesDelay ?? this.pendingDatesDelay,
    getMediaTypeCounts: () async {
      mediaTypeCountCalls++;
      return mediaTypeCounts;
    },
    getSharedLibrary: () async {
      if (!_hasSharedMode) return const SharedLibrary.off();
      if (sharedLibraryError case final error?) throw error;
      return sharedLibrary ?? SharedLibrary(path: sharedRoot, groupId: 1);
    },
    moveShared: ({required add, required photos}) async {
      if (!_hasSharedMode) {
        return (
          moved: const <({String serial, String relPath})>[],
          skipped: const <({String serial, String relPath, String reason})>[],
        );
      }
      sharedMoves.add((add: add, paths: [for (final p in photos) p.relPath]));
      final moved = [
        for (final p in photos)
          if (!sharedSkips.containsKey(p.relPath)) p,
      ];
      var own = [...(libraryNames ?? const <String>[])];
      var shared = [...(sharedPhotos ?? const <String>[])];
      for (final photo in moved) {
        final name = photo.relPath.split('/').last;
        final (from, to) = add ? (own, shared) : (shared, own);
        final left = [...from]..remove(name);
        final grown = [...to, name];
        own = add ? left : grown;
        shared = add ? grown : left;
      }
      libraryNames = own;
      sharedPhotos = shared;
      return (
        moved: moved,
        skipped: [
          for (final p in photos)
            if (sharedSkips[p.relPath] case final reason?)
              (serial: p.serial, relPath: p.relPath, reason: reason),
        ],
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
            query.isEmpty ? 'recent($offset)' : 'recent($offset, q: $query)',
          );
          lastRecentSort = sort;
          final error = recentError;
          if (error != null) throw error;
          final filtered = query.isEmpty
              ? recentPhotos
              : [
                  for (final name in recentPhotos)
                    if (name.toLowerCase().contains(query.toLowerCase())) name,
                ];
          final start = offset.clamp(0, filtered.length);
          final end = (start + limit).clamp(start, filtered.length);
          return wire.PaginatedPhotosResponse(
            photos: [
              for (final name in filtered.sublist(start, end))
                wire.PhotoItem(
                  relPath: '$recentDir/$name',
                  fileName: name,
                  size: 1,
                  mtime: 0,
                  serial: defaultSerial,
                ),
            ],
            total: filtered.length,
            offset: start,
            limit: limit,
          );
        },
    getPhotos:
        getPhotos ??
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
          askedPhotosFilters.add(filter);
          final perFilterError = photosErrorFor?.call(filter);
          if (perFilterError != null) throw perFilterError;
          final error = query.isEmpty ? photosError : searchError;
          if (error != null) throw error;
          if (_hasSharedMode) {
            final all = [
              for (final name in sharedPhotos ?? const <String>[])
                (path: '$sharedRoot/2026/08/$name', shared: true),
              if (!filter.shared)
                for (final name in libraryNames ?? const <String>[])
                  (path: '$libraryDir/$name', shared: false),
            ].where((photo) => photo.path.contains(filter.q)).toList();
            return wire.PaginatedPhotosResponse(
              photos: [
                for (final photo
                    in all.skip(offset).take(wholeListing ? all.length : limit))
                  wire.PhotoItem(
                    relPath: photo.path,
                    fileName: photo.path.split('/').last,
                    size: 1,
                    mtime: 1700000000,
                    serial: defaultSerial,
                    inSharedLibrary: photo.shared,
                  ),
              ],
              total: all.length,
              offset: offset,
              limit: limit,
              folderFilter: folderFilter,
            );
          }
          if (mediaKinds != null || libraryNames != null) {
            final sourceNames = libraryNames ?? mediaKinds!.keys.toList();
            final matched = [
              for (final name in sourceNames)
                if ((filter.kind == null ||
                        (mediaKinds?[name]?.contains(filter.kind) ?? false)) &&
                    (query.isEmpty ||
                        name.toLowerCase().contains(query.toLowerCase())))
                  name,
            ];
            final start = offset.clamp(0, matched.length);
            final end = (start + limit).clamp(start, matched.length);
            return wire.PaginatedPhotosResponse(
              photos: [
                for (final name in matched.sublist(start, end))
                  wire.PhotoItem(
                    relPath: libraryDir.isEmpty ? name : '$libraryDir/$name',
                    fileName: name,
                    size: 1,
                    mtime: 0,
                    serial: defaultSerial,
                  ),
              ],
              total: matched.length,
              offset: start,
              limit: limit,
              pendingDates: pendingDates,
              folderFilter: folderFilter,
            );
          }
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
                fakeWirePhoto(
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
        getPhotoTimeline ??
        ({
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async {
          calls.add('timeline');
          lastTimelineFilter = filter;
          askedTimelineFilters.add(filter);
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
      final error = downloadError;
      if (error != null) throw error;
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
      final list = albumsOverride ?? albums;
      if (!countFiles) return list;
      return [
        for (final a in list)
          fakePhotoAlbum(
            a.id,
            a.name,
            smartType: a.smartType,
            count: albumFiles[a.id]?.length ?? 0,
          ),
      ];
    },
    createAlbum: (name, {int? parentId}) async {
      calls.add('create($name, $parentId)');
      final album = fakePhotoAlbum(9, name);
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
    listDevices: listDevices ?? () async => devices,
    uploadFiles:
        uploadFiles ??
        (
          path,
          files, {
          String? serial,
          bool overwrite = false,
          bool keepBoth = false,
        }) async {
          calls.add('upload(${files.length}, $serial, keepBoth: $keepBoth)');
          uploadPaths.add(path);
          return landedPaths;
        },
    readDroppedFile: readDroppedFile ?? (_) async => null,
    renderFromBytes: renderFromBytes ?? renderThumbnailFromBytes,
    renderPreviewBytes: renderPreviewBytes ?? renderPreviewFromBytes,
    renderFromPath: renderFromPath ?? (_, _) async => null,
    renderDroppedFile: renderDroppedFile ?? (_) async => null,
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
