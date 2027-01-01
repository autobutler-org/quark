import 'dart:async';
import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:photo_manager/photo_manager.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/photo_bytes_cache.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/models/auto_add_rule.dart';
import 'package:quark/models/collection_rules.dart';
import 'package:quark/models/download_strip.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/montage_photo.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_comments.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_media_type_counts.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/photo_timeline.dart';
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/models/save_to_phone.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/controllers/slideshow_controller.dart';
import 'package:quark/models/slideshow_photo.dart';
import 'package:quark/services/album_service.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/demo_photos_service.dart';
import 'package:quark/services/dropped_file_reader.dart';
import 'package:quark/services/favorites_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/client_thumbnails.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/photo_backup_reporter.dart';
import 'package:quark/services/photo_preset_service.dart';
import 'package:quark/services/photo_visibility_service.dart';
import 'package:quark/services/shared_library_service.dart';
import 'package:quark/services/private_photo_purge.dart';
import 'package:quark/services/upload_batch.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/album_link.dart' as link;
import 'package:quark/utils/album_order.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/photo_grid_config.dart';
import 'package:quark/utils/photo_month_sections.dart';
import 'package:quark/utils/quark_widget_items.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/task_pool.dart';
import 'package:quark/utils/thumbnail_version.dart';
import 'package:quark/utils/upload_destination.dart';
import 'package:quark/utils/upload_tree_utils.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Which photos the grid shows.
enum PhotoCategory { quark, mobile, all, favorites }

/// A photo loaded for the image viewer: its bytes, its name, and the
/// `relPath` and serial of a Quark-stored photo (both null for a device
/// photo). The shape `ImageViewerPage.onLoadImage` asks for.
typedef LoadedPhoto = (Uint8List?, String, String?, String?);

/// How adding the selection to an album went, so the page can word it.
@immutable
class AddToAlbumOutcome {
  /// Creates an outcome.
  const AddToAlbumOutcome({
    required this.added,
    this.alreadyIn = 0,
    required this.skipped,
    required this.failed,
    this.error,
    this.addedPhotos = const [],
  });

  /// Photos the Quark added.
  final int added;

  /// Where the photos the Quark added are stored, for
  /// [PhotosController.undoAddToAlbum]. Empty from an upload.
  final List<({String serial, String relPath})> addedPhotos;

  /// Photos the album already held, which the Quark left as they were
  /// (#3361).
  final int alreadyIn;

  /// Device photos, which cannot go into an album yet.
  final int skipped;

  /// Photos the Quark refused or never answered for.
  final int failed;

  /// What the last failed photo threw, for the page to word; null when
  /// nothing failed.
  final Object? error;
}

/// How an action on the whole selection went (#4154), so the page can say
/// how many failed. The photos that failed stay selected.
@immutable
class SelectionOutcome {
  /// Creates an outcome.
  const SelectionOutcome({this.done = 0, this.failed = 0, this.error});

  /// Photos the action worked on.
  final int done;

  /// Photos the Quark refused or never answered for.
  final int failed;

  /// What the last failure threw, for the page to word; null when nothing
  /// failed.
  final Object? error;

  /// How many photos the action was run on.
  int get total => done + failed;
}

/// Everything the photos page shows and does, kept out of its [State]
/// (#1732).
///
/// Owns the Quark photo pages, the device photos, favorites, the category,
/// the selection, and the album tree, and makes every service call behind
/// them. The page keeps navigation, dialogs, sheets and snack bars, and turns
/// failures into copy.
///
/// Starts out showing the first page and favorites the last visit left in
/// [PhotosListCache], so coming back to Photos draws the grid at once while
/// [refresh] runs; every good refresh and favorite toggle writes back to it
/// (#1778). The album tree, and the items of an album opened before, come
/// out of [AlbumsCache] the same way (#1779).
///
/// A search by file name ([setSearchQuery], #2059) narrows whatever the grid
/// shows. The library's matches come from the photos list (`q`), one page at
/// a time, and the total is the match count (#3523). An album's items and the
/// device's photos are all on hand and are filtered here.
///
/// A [PhotoFilter] ([setFilter], #3567) narrows the library, Recently added,
/// the open album and the search to the account's favorites and tags on the
/// Quark, and a change of it lists them again in the same sort. The
/// Favorites tab lists the library through `favorite=true`, so it pages over
/// every favorite rather than the pages already loaded.
///
/// Recently added ([showSmartAlbum], #4180) is the library narrowed to the
/// photos added in the last [recentlyAddedDays] days, in the grid's own sort,
/// paged like the library; its count shows in the sidebar. Recently deleted
/// is the trash's, so it only marks the sidebar row here.
///
/// A media type view ([showMediaType], #4178) is the library narrowed to one
/// kind of media through [filter]'s `kind`, and [mediaTypeCounts] says which
/// views the sidebar lists.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class PhotosController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  PhotosController({
    Future<wire.PaginatedPhotosResponse> Function({
          int offset,
          int limit,
          String? serial,
          PhotoSortField sort,
          PhotoSortOrder order,
          PhotoFilter filter,
        })
        getPhotos =
        FilesService.getPhotos,
    Future<wire.PaginatedPhotosResponse> Function({
          int offset,
          int limit,
          PhotoSortField sort,
          PhotoSortOrder order,
          PhotoFilter filter,
        })
        getRecentPhotos =
        PhotosController.recentPhotos,
    Future<PhotoTimelineResponse> Function({
          PhotoSortField sort,
          PhotoSortOrder order,
          PhotoFilter filter,
        })
        getPhotoTimeline =
        FilesService.getPhotoTimeline,
    Future<PhotoMediaTypeCounts> Function() getMediaTypeCounts =
        FilesService.getMediaTypeCounts,
    Future<List<AssetEntity>> Function() loadDeviceAssets =
        PhotosController.deviceAssets,
    String? Function() activeHost = PhotosController._appActiveHost,
    Future<Set<String>> Function() listFavoriteKeys =
        FavoritesService.listFavoriteKeys,
    Future<bool> Function({required String relPath, String? serial})
        toggleFavorite =
        FavoritesService.toggle,
    Future<Uint8List?> Function(
          String filePath, {
          String? serial,
          String? fileName,
        })
        downloadFileBytes =
        FilesService.downloadFileBytes,
    Uri Function(String filePath, {String? serial, String? size}) thumbnailUrl =
        FilesService.constructThumbnailUrl,
    Uri Function(String filePath, {String? serial}) mediaUrl =
        FilesService.constructMediaUrl,
    Future<List<PhotoAlbum>> Function({bool tree}) listAlbums =
        AlbumService.listAlbums,
    Future<PhotoAlbum> Function(String name, {int? parentId}) createAlbum =
        AlbumService.createAlbum,
    Future<PhotoAlbum> Function(int id, String name) renameAlbum =
        AlbumService.renameAlbum,
    Future<void> Function(int id) deleteAlbum = AlbumService.deleteAlbum,
    Future<PhotoAlbum> Function({
          String? preset,
          String name,
          CollectionRules? rules,
        })
        createCollection =
        AlbumService.createCollection,
    Future<PhotoAlbum> Function(int id, CollectionRules rules)
        setCollectionRules =
        AlbumService.setCollectionRules,
    Future<PhotoAlbum> Function(int id) convertCollection =
        AlbumService.convertCollection,
    Future<List<CollectionExclusion>> Function(int id)
        listCollectionExclusions =
        AlbumService.listCollectionExclusions,
    Future<void> Function(int id, CollectionExclusion photo)
        restoreCollectionExclusion =
        AlbumService.restoreCollectionExclusion,
    Future<PhotoAlbum> Function(int id, AutoAddRule rule, {bool paused})
        setAutoAdd =
        AlbumService.setAutoAdd,
    Future<PhotoAlbum> Function(int id) removeAutoAdd =
        AlbumService.removeAutoAdd,
    Future<bool> Function(
          int albumId, {
          required String deviceSerial,
          required String relPath,
        })
        addPhotoToAlbum =
        AlbumService.addPhotoToAlbum,
    Future<void> Function(
          int albumId, {
          required String deviceSerial,
          required String relPath,
        })
        removePhotoFromAlbum =
        AlbumService.removePhotoFromAlbum,
    Future<PhotoAlbum> Function(
          int albumId, {
          required String deviceSerial,
          required String relPath,
        })
        setAlbumCover =
        AlbumService.setAlbumCover,
    Future<void> Function(int albumId, List<int> itemIds) reorderAlbum =
        AlbumService.reorderAlbum,
    Future<List<PhotoAlbumItem>> Function(
          int albumId, {
          PhotoSortField sort,
          PhotoSortOrder order,
          PhotoFilter filter,
        })
        listAlbumItems =
        AlbumService.listAlbumItems,
    Future<List<StorageDevice>> Function() listDevices = listDevicesFresh,
    bool countDevices = true,
    Future<List<String>> Function(
          String uploadPath,
          List<http.MultipartFile> files, {
          String? serial,
          bool overwrite,
          bool keepBoth,
        })
        uploadFiles =
        FilesService.uploadFilesFromFormData,
    Future<void> Function(List<String> relPaths, {String? serial})
        recordBackup =
        PhotoBackupReporter.recordUploads,
    Future<Uint8List?> Function(DropItemFile file) readDroppedFile =
        readDroppedFileBytes,
    Future<Uint8List?> Function(String name, Uint8List bytes) renderFromBytes =
        renderThumbnailFromBytes,
    Future<Uint8List?> Function(DropItemFile file) renderDroppedFile =
        renderDroppedFileThumbnail,
    Future<Uint8List?> Function(String name, String path) renderFromPath =
        renderThumbnailFromPath,
    Future<Uint8List?> Function(String name, Uint8List bytes)
        renderPreviewBytes =
        renderPreviewFromBytes,
    Future<Uint8List?> Function(String name, String path) renderPreviewPath =
        renderPreviewFromPath,
    Future<SavedDownload?> Function(
          String filePath, {
          String? serial,
          String? fileName,
          DownloadStrip? strip,
        })
        saveFile =
        FilesService.saveFile,
    Future<String?> Function(List<({String serial, String filePath})> paths)
        saveSelectionZip =
        FilesService.saveSelectionZip,
    Future<String> Function(String relPath, {String? serial}) copyPhoto =
        FilesService.copyPhoto,
    Future<List<PhotoPreset>> Function() listPresets =
        PhotoPresetService.listPresets,
    Future<int> Function(
          PhotoAdjustments adjustments,
          List<PresetPhoto> photos, {
          bool asCopies,
          String? presetName,
        })
        applyAdjustments =
        PhotoPresetService.applyAdjustments,
    Future<void> Function(
          String rootDir,
          String fileName, {
          String? deviceSerial,
        })
        deleteFile =
        FilesService.deleteFile,
    Future<void> Function(
          List<String> filePaths, {
          String? rootDir,
          String? deviceSerial,
        })
        deleteFiles =
        FilesService.deleteFiles,
    Future<void> Function(
          PhotoMark mark, {
          required bool marked,
          required List<({String serial, String relPath})> photos,
        })
        markPhotos =
        PhotoVisibilityService.mark,
    Future<SharedLibrary> Function() getSharedLibrary =
        SharedLibraryService.get,
    Future<SharedLibraryMove> Function({
          required bool add,
          required List<({String serial, String relPath})> photos,
        })
        moveShared =
        SharedLibraryService.move,
    Future<void> Function(Iterable<PurgedPhoto> photos) purgePhotos =
        purgeCachedPhotos,
    Duration searchDelay = searchDebounce,
    Duration pendingDatesDelay = pendingDatesRetry,
    PhotoBytesCache? bytesCache,
    PhotosListCache? listCache,
    AlbumsCache? albumsCache,
    bool isWeb = kIsWeb,
    bool Function()? isAdmin,
    String? Function()? currentUsername,
  }) : _getPhotos = getPhotos,
       _getRecentPhotos = getRecentPhotos,
       _getPhotoTimeline = getPhotoTimeline,
       _getMediaTypeCounts = getMediaTypeCounts,
       _loadDeviceAssets = loadDeviceAssets,
       _activeHost = activeHost,
       _listFavoriteKeys = listFavoriteKeys,
       _toggleFavorite = toggleFavorite,
       _downloadFileBytes = downloadFileBytes,
       _thumbnailUrl = thumbnailUrl,
       _mediaUrl = mediaUrl,
       _listAlbums = listAlbums,
       _createAlbum = createAlbum,
       _renameAlbum = renameAlbum,
       _deleteAlbum = deleteAlbum,
       _createCollection = createCollection,
       _setCollectionRules = setCollectionRules,
       _convertCollection = convertCollection,
       _listCollectionExclusions = listCollectionExclusions,
       _restoreCollectionExclusion = restoreCollectionExclusion,
       _setAutoAdd = setAutoAdd,
       _removeAutoAdd = removeAutoAdd,
       _addPhotoToAlbum = addPhotoToAlbum,
       _removePhotoFromAlbum = removePhotoFromAlbum,
       _setAlbumCover = setAlbumCover,
       _reorderAlbum = reorderAlbum,
       _listAlbumItems = listAlbumItems,
       _listDevices = listDevices,
       _countDevices = countDevices,
       _uploadFiles = uploadFiles,
       _isAdmin = isAdmin ?? (() => AppSettings.instance.isAdmin.value),
       _currentUsername =
           currentUsername ?? (() => AppSettings.instance.username),
       _recordBackup = recordBackup,
       _readDroppedFile = readDroppedFile,
       _renderFromBytes = renderFromBytes,
       _renderDroppedFile = renderDroppedFile,
       _renderFromPath = renderFromPath,
       _renderPreviewBytes = renderPreviewBytes,
       _renderPreviewPath = renderPreviewPath,
       _saveFile = saveFile,
       _saveSelectionZip = saveSelectionZip,
       _copyPhoto = copyPhoto,
       _listPresets = listPresets,
       _applyAdjustments = applyAdjustments,
       _deleteFile = deleteFile,
       _deleteFiles = deleteFiles,
       _markPhotos = markPhotos,
       _getSharedLibrary = getSharedLibrary,
       _moveShared = moveShared,
       _purgeCachedPhotos = purgePhotos,
       _searchDelay = searchDelay,
       _pendingDatesDelay = pendingDatesDelay,
       _bytesCache = bytesCache ?? PhotoBytesCache.instance,
       _listCache = listCache ?? PhotosListCache.instance,
       _albumsCache = albumsCache ?? AlbumsCache.instance,
       _isWeb = isWeb {
    // With no host there is a different page to show, not an old grid.
    if (_activeHost() == null) return;
    _showKept();
    // A cold launch may still be reading the last listings off disk; show
    // them once they are in, unless the Quark has answered first (#1781).
    if (_quarkLoaded && !_albumsLoading) return;
    unawaited(
      Future.wait([_listCache.hydrate(), _albumsCache.hydrate()]).then((_) {
        if (isDisposed || _activeHost() == null) return;
        if (_showKept()) notifyListeners();
      }),
    );
  }

  /// Shows what the caches kept for anything the Quark has not answered for
  /// yet: the album tree, and the Quark photos with their favorites. Whether
  /// it showed anything.
  bool _showKept() {
    var shown = false;
    final albums = _albumsLoading ? _albumsCache.albums : null;
    if (albums != null) {
      _albums = albums;
      _albumsLoading = false;
      shown = true;
    }
    if (_quarkLoaded) return shown;
    final favorites = _favoriteKeys.isEmpty ? _listCache.favoriteKeys : null;
    if (favorites != null && favorites.isNotEmpty) {
      _favoriteKeys.addAll(favorites);
      shown = true;
    }
    final cached = _listCache.photos(sort: _sortField, order: _sortOrder);
    if (cached == null) return shown;
    _slotQuark(cached.total, [(offset: 0, photos: cached.photos)]);
    _libraryTotal = cached.total;
    _libraryTotalFilter = PhotoFilter.none;
    _quarkSort = (_sortField, _sortOrder);
    _pendingDates = cached.pendingDates;
    _quarkLoaded = true;
    return true;
  }

  /// A controller over Demo mode's bundled sample library (#1746).
  ///
  /// Every Quark-bound photo and album call is swapped for its
  /// [DemoPhotosService] stand-in, and the Quark's search is left out, so
  /// nothing it shows comes from, or is asked of, a Quark. The phone's own
  /// photos stay out too, and with them the permission prompt (#5668). The
  /// samples get caches of their own, so they never show for the Quark.
  factory PhotosController.demo() => PhotosController(
    listCache: PhotosListCache(),
    albumsCache: AlbumsCache(),
    loadDeviceAssets: () async => const [],
    getPhotos: DemoPhotosService.getPhotos,
    // Every sample counts as recent; none of it asks a Quark.
    getRecentPhotos:
        ({
          offset = 0,
          limit = 50,
          sort = PhotoSortField.added,
          order = PhotoSortOrder.desc,
          filter = PhotoFilter.none,
        }) => DemoPhotosService.getPhotos(
          offset: offset,
          limit: limit,
          sort: sort,
          order: order,
          filter: filter,
        ),
    getPhotoTimeline: DemoPhotosService.getPhotoTimeline,
    // The samples have no kinds on a Quark, so the section stays out.
    getMediaTypeCounts: () async => PhotoMediaTypeCounts.empty,
    // Nor does anyone share them.
    getSharedLibrary: () async => const SharedLibrary.off(),
    activeHost: DemoPhotosService.activeHost,
    listFavoriteKeys: DemoPhotosService.listFavoriteKeys,
    toggleFavorite: DemoPhotosService.toggleFavorite,
    downloadFileBytes: DemoPhotosService.downloadFileBytes,
    thumbnailUrl: DemoPhotosService.thumbnailUrl,
    listAlbums: DemoPhotosService.listAlbums,
    createAlbum: DemoPhotosService.createAlbum,
    renameAlbum: DemoPhotosService.renameAlbum,
    deleteAlbum: DemoPhotosService.deleteAlbum,
    addPhotoToAlbum: DemoPhotosService.addPhotoToAlbum,
    removePhotoFromAlbum: DemoPhotosService.removePhotoFromAlbum,
    setAlbumCover: DemoPhotosService.setAlbumCover,
    reorderAlbum: DemoPhotosService.reorderAlbum,
    listAlbumItems:
        (
          id, {
          sort = PhotoSortField.taken,
          order = PhotoSortOrder.desc,
          filter = PhotoFilter.none,
        }) async => DemoPhotosService.listAlbumItems(
          id,
          sort: sort,
          order: order,
          filter: filter,
        ),
    // Upload still asks for the devices when tapped; loading does not.
    countDevices: false,
  );

  /// How many Quark photos one page fetches.
  static const int pageSize = 50;

  /// The most photos the Quark returns for one listing, so a [refresh] that
  /// keeps more than this many on screen asks in steps of it.
  static const int maxListing = 200;

  /// How far back Recently added reaches (#4180).
  static const int recentlyAddedDays = 30;

  /// One page of the photos added in the last [recentlyAddedDays] days, from
  /// the photos list.
  static Future<wire.PaginatedPhotosResponse> recentPhotos({
    int offset = 0,
    int limit = pageSize,
    PhotoSortField sort = PhotoSortField.added,
    PhotoSortOrder order = PhotoSortOrder.desc,
    PhotoFilter filter = PhotoFilter.none,
  }) => FilesService.getPhotos(
    offset: offset,
    limit: limit,
    sort: sort,
    order: order,
    filter: filter,
    addedWithinDays: recentlyAddedDays,
  );

  /// How many device photos the first (and only) page fetches.
  static const int deviceAssetPageSize = 200;

  /// How long typing has to pause before the Quark is asked to search.
  static const Duration searchDebounce = Duration(milliseconds: 300);

  /// How long to wait before asking the Quark again while it is still
  /// reading capture dates (#3356). Only the photos are asked again, and only
  /// while the count keeps dropping (#3365).
  static const Duration pendingDatesRetry = Duration(seconds: 3);

  final Future<wire.PaginatedPhotosResponse> Function({
    int offset,
    int limit,
    String? serial,
    PhotoSortField sort,
    PhotoSortOrder order,
    PhotoFilter filter,
  })
  _getPhotos;
  final Future<wire.PaginatedPhotosResponse> Function({
    int offset,
    int limit,
    PhotoSortField sort,
    PhotoSortOrder order,
    PhotoFilter filter,
  })
  _getRecentPhotos;
  final Future<PhotoMediaTypeCounts> Function() _getMediaTypeCounts;
  final Future<SharedLibrary> Function() _getSharedLibrary;
  final Future<SharedLibraryMove> Function({
    required bool add,
    required List<({String serial, String relPath})> photos,
  })
  _moveShared;
  final Future<PhotoTimelineResponse> Function({
    PhotoSortField sort,
    PhotoSortOrder order,
    PhotoFilter filter,
  })
  _getPhotoTimeline;
  final Future<List<AssetEntity>> Function() _loadDeviceAssets;
  final String? Function() _activeHost;
  final Future<Set<String>> Function() _listFavoriteKeys;
  final Future<bool> Function({required String relPath, String? serial})
  _toggleFavorite;
  final Future<Uint8List?> Function(
    String filePath, {
    String? serial,
    String? fileName,
  })
  _downloadFileBytes;
  final Uri Function(String filePath, {String? serial, String? size})
  _thumbnailUrl;
  final Uri Function(String filePath, {String? serial}) _mediaUrl;
  final Future<List<PhotoAlbum>> Function({bool tree}) _listAlbums;
  final Future<PhotoAlbum> Function(String name, {int? parentId}) _createAlbum;
  final Future<PhotoAlbum> Function(int id, String name) _renameAlbum;
  final Future<PhotoAlbum> Function({
    String? preset,
    String name,
    CollectionRules? rules,
  })
  _createCollection;
  final Future<PhotoAlbum> Function(int id, CollectionRules rules)
  _setCollectionRules;
  final Future<PhotoAlbum> Function(int id) _convertCollection;
  final Future<List<CollectionExclusion>> Function(int id)
  _listCollectionExclusions;
  final Future<void> Function(int id, CollectionExclusion photo)
  _restoreCollectionExclusion;
  final Future<PhotoAlbum> Function(int id, AutoAddRule rule, {bool paused})
  _setAutoAdd;
  final Future<PhotoAlbum> Function(int id) _removeAutoAdd;
  final Future<void> Function(int id) _deleteAlbum;
  final Future<bool> Function(
    int albumId, {
    required String deviceSerial,
    required String relPath,
  })
  _addPhotoToAlbum;
  final Future<void> Function(
    int albumId, {
    required String deviceSerial,
    required String relPath,
  })
  _removePhotoFromAlbum;
  final Future<PhotoAlbum> Function(
    int albumId, {
    required String deviceSerial,
    required String relPath,
  })
  _setAlbumCover;
  final Future<void> Function(int albumId, List<int> itemIds) _reorderAlbum;
  final Future<List<PhotoAlbumItem>> Function(
    int albumId, {
    PhotoSortField sort,
    PhotoSortOrder order,
    PhotoFilter filter,
  })
  _listAlbumItems;
  final Future<List<StorageDevice>> Function() _listDevices;

  /// Whether a refresh lists the devices for [canChooseUploadDevice]. Demo
  /// mode turns it off, so loading the page asks nothing of a Quark.
  final bool _countDevices;
  final Future<List<String>> Function(
    String uploadPath,
    List<http.MultipartFile> files, {
    String? serial,
    bool overwrite,
    bool keepBoth,
  })
  _uploadFiles;

  /// The signed-in account, which decides where an upload may go (#5140).
  final bool Function() _isAdmin;
  final String? Function() _currentUsername;
  final Future<void> Function(List<String> relPaths, {String? serial})
  _recordBackup;
  final Future<Uint8List?> Function(DropItemFile file) _readDroppedFile;
  final Future<Uint8List?> Function(String name, Uint8List bytes)
  _renderFromBytes;
  final Future<Uint8List?> Function(DropItemFile file) _renderDroppedFile;
  final Future<Uint8List?> Function(String name, String path) _renderFromPath;

  /// Renders a HEIC's or video's screen-sized preview at upload (#4470).
  final Future<Uint8List?> Function(String name, Uint8List bytes)
  _renderPreviewBytes;
  final Future<Uint8List?> Function(String name, String path)
  _renderPreviewPath;
  final Future<SavedDownload?> Function(
    String filePath, {
    String? serial,
    String? fileName,
    DownloadStrip? strip,
  })
  _saveFile;
  final Future<String?> Function(List<({String serial, String filePath})> paths)
  _saveSelectionZip;
  final Future<String> Function(String relPath, {String? serial}) _copyPhoto;
  final Future<List<PhotoPreset>> Function() _listPresets;
  final Future<int> Function(
    PhotoAdjustments adjustments,
    List<PresetPhoto> photos, {
    bool asCopies,
    String? presetName,
  })
  _applyAdjustments;
  final Future<void> Function(
    String rootDir,
    String fileName, {
    String? deviceSerial,
  })
  _deleteFile;
  final Future<void> Function(
    List<String> filePaths, {
    String? rootDir,
    String? deviceSerial,
  })
  _deleteFiles;
  final Future<void> Function(
    PhotoMark mark, {
    required bool marked,
    required List<({String serial, String relPath})> photos,
  })
  _markPhotos;
  final Future<void> Function(Iterable<PurgedPhoto> photos) _purgeCachedPhotos;

  final Duration _searchDelay;
  final Duration _pendingDatesDelay;
  final PhotoBytesCache _bytesCache;
  final PhotosListCache _listCache;
  final AlbumsCache _albumsCache;
  final bool _isWeb;

  /// The Quark's library in [_quarkSort], one slot per photo however many
  /// pages have loaded (#4494): a slot whose page has not arrived holds a
  /// [_Photo.placeholder]. Its length is [_quarkTotal] once a listing has
  /// answered, so the grid lays the whole library out at once, and a jump
  /// anywhere in it loads only the page it lands on.
  List<_Photo> _quark = const [];

  /// The pages of [_quark] that have loaded, by page number, [pageSize]
  /// slots each, those on their way, and those that failed since the last
  /// refresh.
  final Set<int> _quarkPages = {};
  final Set<int> _failedQuarkPages = {};
  final Map<int, Future<void>> _quarkPagesInFlight = {};

  /// Monotonically incremented whenever a sparse page load fills slots in
  /// [_quark], with the lowest filled slot offset, so [PhotosPage] can
  /// re-align an anchored scroll target when sections above it expand.
  int _sparseLoadVersion = 0;
  int? _lastSparseLoadOffset;

  /// Incremented when a sparse page load fills slots in the library.
  int get sparseLoadVersion => _sparseLoadVersion;

  /// The starting slot index filled by the most recent sparse page load.
  int? get lastSparseLoadOffset => _lastSparseLoadOffset;

  /// How many of [_quark]'s photos each month holds, in its order, from the
  /// Quark (#4494); null until it answers, or when it could not.
  List<({int year, int month, int count})>? _quarkTimeline;

  /// How far out the grid is zoomed under a date sort (#4173). Only for as
  /// long as the page lives.
  PhotoZoomLevel _zoomLevel = PhotoZoomLevel.days;

  /// Whether the timeline scrubber's thumb is being dragged, which holds
  /// back the pages its passing would ask for until it lets go.
  bool _scrubbing = false;

  /// The sort [_quark] arrived in, which a failed refresh into another sort
  /// must not leave on screen under the new one's name.
  (PhotoSortField, PhotoSortOrder)? _quarkSort;
  int _quarkTotal = 0;

  /// How many photos the library holds under [_filter] alone, which the
  /// Quark category counts while the Favorites tab narrows [_quark] further,
  /// and the filter that count was measured for.
  int _libraryTotal = 0;
  PhotoFilter? _libraryTotalFilter;

  /// How many library photos the Quark had still to date at the last page,
  /// under the taken sort (#3356). While above zero, [refresh] sets
  /// [_datesTimer] to relist the photos, and each relist that sees it drop
  /// sets it again (#3365).
  int _pendingDates = 0;
  bool _folderFilter = false;
  Timer? _datesTimer;
  bool _quarkLoaded = false;
  bool _isLoadingMore = false;
  List<_Photo> _mobile = const [];
  bool _noHostSelected = false;
  bool _quarkUnreachable = false;
  final Set<String> _favoriteKeys = {};

  /// Bumped by every [refresh], so a page of photos requested before it
  /// cannot land on top of the list it replaced.
  int _generation = 0;

  PhotoCategory _category = PhotoCategory.quark;

  /// What the account narrowed every listing to: its favorites and its tags
  /// (#3567). The file name search is [_query], kept apart so typing does not
  /// list everything again.
  PhotoFilter _filter = PhotoFilter.none;

  /// Whether a change of [_filter] or of the Favorites tab has emptied the
  /// grid and its listing has yet to answer.
  bool _relisting = false;
  bool _categoriesExpanded = false;
  int _columns = PhotoGridConfig.defaultColumns;
  bool _isUploading = false;

  /// How many storage devices the Quark listed at the last refresh.
  int _deviceCount = 0;

  /// How the grid orders photos, loaded from the persisted setting so it
  /// survives navigation and restart (#2509).
  PhotoSortField _sortField = AppSettings.instance.photoSortField.value;
  PhotoSortOrder _sortOrder = AppSettings.instance.photoSortOrder.value;

  /// How the sidebar orders the user's albums, persisted like the grid sort
  /// (#2510).
  AlbumSort _albumSort = AppSettings.instance.albumSort.value;

  /// Whether the grid folds bursts and RAW+JPEG pairs into one tile
  /// (#4184), loaded from the persisted setting.
  bool _stacking = AppSettings.instance.stackPhotos.value;

  /// The stacks open in the grid, every frame its own tile, by stack id.
  /// Only for as long as the page lives.
  final Set<String> _expandedStacks = {};

  bool _selectionMode = false;
  final Set<String> _selectedIds = {};
  bool _actingOnSelection = false;

  /// The photo the last tap, long press, range or drag picked, which a
  /// shift-click extends a range from (#4171).
  String? _selectionAnchor;

  /// What was selected when a drag began, which every update of the drag
  /// adds to, or null with no drag running (#4171).
  Set<String>? _dragBase;

  /// Whether photos are being carried out of the grid.
  bool _carryingPhotos = false;

  /// The album a drop just made, until it has its name.
  int? _namingAlbumId;
  AlbumItem? _addingToAlbum;

  /// The photos [_addingToAlbum] already holds, which cannot be picked.
  Set<String> _albumMemberIds = const {};

  List<PhotoAlbum> _albums = const [];
  bool _albumsLoading = true;

  /// Whether [_albums] is this visit's own answer from the Quark, not the
  /// tree the last visit left in [_albumsCache].
  bool _albumsFetched = false;
  final Set<int> _expandedAlbumIds = {};

  /// Whether the sidebar's whole Albums section is open (#3112). Lives for
  /// as long as the page does, so a reload leaves it alone.
  bool _albumsSectionExpanded = true;

  /// The smart album the sidebar has selected, or null for All photos or an
  /// album (#4180).
  SmartAlbum? _smartAlbum;
  PhotoMediaTypeCounts _mediaTypeCounts = PhotoMediaTypeCounts.empty;
  SharedLibrary _sharedLibrary = const SharedLibrary.off();

  /// The Recently added pages loaded so far, in [_recentSort], and how many
  /// the Quark counts in all. Loaded on every refresh, for the sidebar's
  /// count, whatever the grid shows.
  List<_Photo> _recent = const [];
  (PhotoSortField, PhotoSortOrder)? _recentSort;
  int _recentTotal = 0;
  bool _recentLoaded = false;
  Object? _recentError;

  /// The album the grid was asked to show, or null for the library.
  int? _albumId;

  /// An `?album=` value waiting for the tree's first successful load to be
  /// resolved into [_albumId]. Null once resolved, and for the library. A
  /// failed load keeps it, so an unreachable Quark never erases a shared link.
  String? _pendingLink;

  /// The items of [_albumId], null until they arrive or when they failed.
  List<_Photo>? _albumItems;

  /// The sort [_albumItems] arrived in.
  (PhotoSortField, PhotoSortOrder)? _albumItemsSort;
  Object? _albumError;

  /// The album item id of each photo in [_albumItems], by photo id, which a
  /// custom order is saved by (#4194).
  Map<String, int> _albumItemIds = const {};

  /// The comment counts of the showing album's items, by album item id, which
  /// put a badge on its photos (#4182). The page supplies them.
  Map<int, PhotoCommentSummary> _commentSummaries = const {};

  /// Shows [summaries] as the comment badges on the showing album's photos.
  set commentSummaries(Map<int, PhotoCommentSummary> summaries) {
    if (identical(summaries, _commentSummaries)) return;
    _commentSummaries = summaries;
    notifyListeners();
  }

  /// The album item id of the photo [id] in the showing album, or null when
  /// no album shows or the photo is not one of its items.
  int? albumItemIdOf(String id) => _albumItemIds[id];

  /// Bumped by every album items request, so a slow answer for an album the
  /// user has already left cannot land on the one they moved to.
  int _albumRequest = 0;

  /// What the grid is narrowed to, trimmed; empty shows everything.
  String _query = '';

  /// The search the open album's items were listed with (#4176): the Quark
  /// matched them by caption and tag as well as name, so they are shown as
  /// they arrived. Empty when they are the whole album, which a search
  /// narrows here by name until the Quark answers.
  String _albumItemsQuery = '';

  /// The Quark's matches for a query: the pages loaded so far, in the order
  /// the photos list sent. They outlive a change of query until the new
  /// answer lands, narrowed here meanwhile, so typing never blanks the grid.
  /// [recent] records whether the matches came from Recently added or the
  /// whole library. [total] is the match count. Null when no search has
  /// answered.
  ({String query, bool recent, List<_Photo> photos, int total})? _searchResults;
  Object? _searchError;
  bool _searchPending = false;
  Timer? _searchTimer;

  ({String query, bool recent, List<_Photo> photos, int total})?
  get _matchedSearch {
    final results = _searchResults;
    if (_query.isEmpty ||
        results == null ||
        results.query != _query ||
        results.recent != _showsRecent) {
      return null;
    }
    return results;
  }

  /// Bumped by every search and every change of query, so an answer for
  /// text the user has typed past cannot land.
  int _searchRequest = 0;

  /// The photos the grid shows for [selectedCategory], in the package's
  /// terms.
  /// A burst or a RAW+JPEG pair is one tile showing its pick, counted and
  /// badged, unless it is open, unstacked, or stacking is off (#4184).
  /// A slot of the library whose page has not loaded is a
  /// [PhotoItem.placeholder], which the grid draws as a plain card and
  /// reports to [loadTile] (#4494).
  List<PhotoItem> get photos => [
    for (final (:photo, :members, :expanded, first: _) in _tiles())
      if (photo.isPlaceholder)
        PhotoItem.placeholder(id: photo.id)
      else
        PhotoItem(
          id: photo.id,
          name: photo.name,
          isRemote: photo.isRemote,
          hasLiveVideo: photo.hasLiveVideo,
          isFavorite: _favoriteKeys.contains(photo.id),
          isVideo: photo.isVideo,
          duration: photo.duration,
          stackCount: members.length,
          stackKind: photo.stackKind,
          stackExpanded: expanded,
          projection: photo.projection,
          inSharedLibrary: !_showsShared && _isShared(photo),
          addedByGuest: photo.addedByGuest,
          guestName: photo.guestName,
          commentCount:
              _commentSummaries[_albumItemIds[photo.id]]?.commentCount ?? 0,
          hasNewComments:
              (_commentSummaries[_albumItemIds[photo.id]]?.unseenCount ?? 0) >
              0,
        ),
  ];

  /// The day runs [photos] is split into under a date sort, the Days zoom
  /// level (#4173), headed by the date that sort orders by (#2592), or null
  /// under a name sort, where a date header would split nothing meaningful
  /// (#979). While the Quark is still reading capture dates, the library
  /// under the taken sort is one "Organizing dates…" section instead
  /// (#3356).
  /// A section counts tiles, since it splits the grid's list; a folded stack
  /// falls under its pick's day. A run of slots not loaded yet falls under
  /// the month [timeline] puts it in (#4494).
  /// An album in its custom order has none either (#4194).
  List<PhotoGridSection>? get photoSections {
    if (_sortField == PhotoSortField.name || customOrder) return null;
    final tiles = _tiles();
    if (isOrganizingDates) return organizingDatesSections(tiles.length);
    final months = _monthOfIndex();
    final entries = <PhotoDayEntry>[];
    for (final (:photo, members: _, expanded: _, :first) in tiles) {
      if (!photo.isPlaceholder) {
        entries.add((date: _sortDate(photo), year: null, month: null));
        continue;
      }
      // Without the Quark's months, a slot joins the run before it.
      final month = months(first);
      entries.add(
        month == null
            ? entries.lastOrNull ?? (date: null, year: null, month: null)
            : (date: null, year: month.year, month: month.month),
      );
    }
    return photoDaySections(entries);
  }

  /// The date [_sortField] orders [photo] by: when it was taken under the
  /// taken sort, where known, and when it was added otherwise.
  DateTime? _sortDate(_Photo photo) => _sortField == PhotoSortField.taken
      ? photo.takenDate ?? photo.date
      : photo.date;

  bool get _timelineAllowed =>
      _sortField != PhotoSortField.name &&
      !customOrder &&
      _query.isEmpty &&
      !isOrganizingDates &&
      !_showsDeleted;

  /// Whether the grid has zoom levels and a timeline scrubber (#4173): only
  /// under a date sort (JN-PH-018), not while the Quark is still dating
  /// photos or a search is narrowing the grid, and not when every visible
  /// photo is undated (which leaves no months to zoom out to).
  bool get showsTimeline {
    if (!_timelineAllowed) return false;
    final visible = _visible();
    if (visible.isEmpty) return true;
    return _visibleMonths(visible).isNotEmpty;
  }

  /// How far out the grid is zoomed: [PhotoZoomLevel.days] wherever
  /// [showsTimeline] is off or selection mode is active.
  PhotoZoomLevel get zoomLevel =>
      showsTimeline && !_selectionMode ? _zoomLevel : PhotoZoomLevel.days;

  /// Zooms the grid to [level] (#4173). Ignored while selecting photos.
  void setZoomLevel(PhotoZoomLevel level) {
    if (_selectionMode || level == _zoomLevel) return;
    _zoomLevel = level;
    notifyListeners();
  }

  /// The months of what the grid shows, in its order, each with how many
  /// photos it holds and its first loaded ones, for the scrubber and the
  /// Years and Months zoom levels (#4494). Empty wherever [showsTimeline]
  /// is off.
  ///
  /// The library's months come from the Quark, so they cover pages not
  /// loaded yet, Favorites' too (#3567); an album and the device's photos
  /// are loaded whole and counted here. All photos is the library's months
  /// followed by the device's, the order the grid shows them in.
  List<PhotoTimelineMonth> get timeline {
    if (!_timelineAllowed) return const [];
    final visible = _visible();
    final months = <PhotoTimelineMonth>[];
    var start = 0;
    for (final (:year, :month, :count) in _visibleMonths(visible)) {
      final end = math.min(start + count, visible.length);
      months.add(
        PhotoTimelineMonth(
          year: year,
          month: month,
          count: count,
          startIndex: start,
          photos: [
            for (final photo in visible.sublist(start, end).take(_monthPhotos))
              if (!photo.isPlaceholder) _itemOf(photo),
          ],
        ),
      );
      start = end;
    }
    return months;
  }

  /// How many of a month's loaded photos [timeline] carries: a row of the
  /// Months level at its widest, and a year's cover.
  static const int _monthPhotos = 16;

  PhotoItem _itemOf(_Photo photo) => PhotoItem(
    id: photo.id,
    name: photo.name,
    isRemote: photo.isRemote,
    hasLiveVideo: photo.hasLiveVideo,
    isFavorite: _favoriteKeys.contains(photo.id),
    isVideo: photo.isVideo,
    duration: photo.duration,
  );

  /// The months of [visible], in order: the Quark's own count for the
  /// library's slots when it has one, and runs of [_sortDate] for anything
  /// loaded whole.
  List<({int year, int month, int count})> _visibleMonths(
    List<_Photo> visible,
  ) {
    final quarkMonths = _quarkTimeline;
    final library =
        !_showsAlbum &&
        !_showsRecent &&
        quarkMonths != null &&
        (_isWeb || _shownCategory != PhotoCategory.mobile);
    final rest = library ? visible.skip(_quark.length) : visible;
    final months = <({int year, int month, int count})>[
      ...?(library ? quarkMonths : null),
    ];
    final restStart = months.length;
    for (final photo in rest) {
      final date = _sortDate(photo)?.toLocal();
      final last = months.length > restStart ? months.last : null;
      if (date == null && last != null) {
        months.last = (
          year: last.year,
          month: last.month,
          count: last.count + 1,
        );
      } else if (date == null) {
        // An undated photo leads; it takes the month of the photos after it.
        months.add((year: 0, month: 1, count: 1));
      } else if (last != null &&
          (last.year == 0 ||
              (last.year == date.year && last.month == date.month))) {
        months.last = (
          year: date.year,
          month: date.month,
          count: last.count + 1,
        );
      } else {
        months.add((year: date.year, month: date.month, count: 1));
      }
    }
    return [
      for (final month in months)
        if (month.year != 0) month,
    ];
  }

  /// Looks up the month the timeline puts the photo at index i of [_visible]
  /// in, or null past its end.
  /// The months are counted on the first lookup, so a grid with nothing
  /// to look up never counts them.
  ({int year, int month})? Function(int i) _monthOfIndex() {
    List<({int year, int month, int count})>? counted;
    final ends = <int>[];
    return (i) {
      final months = counted ??= _visibleMonths(_visible());
      if (ends.isEmpty) {
        var end = 0;
        for (final month in months) {
          ends.add(end += month.count);
        }
      }
      // The first month ending past i, by binary search.
      var low = 0;
      var high = ends.length;
      while (low < high) {
        final mid = (low + high) ~/ 2;
        if (ends[mid] > i) {
          high = mid;
        } else {
          low = mid + 1;
        }
      }
      if (low >= months.length) return null;
      return (year: months[low].year, month: months[low].month);
    };
  }

  /// Whether the library grid is waiting on the Quark to read capture dates
  /// before it can head photos by when they were taken (#3356).
  bool get isOrganizingDates =>
      _sortField == PhotoSortField.taken &&
      _pendingDates > 0 &&
      !_showsAlbum &&
      !_showsRecent &&
      !_showsDeleted;

  /// Whether the account's photo folders setting leaves some folders out of
  /// the library on screen (#4172). An album and Recently deleted show their
  /// own items whatever the setting, so neither says so.
  bool get isFolderFiltered => _folderFilter && !_showsAlbum && !_showsDeleted;

  /// How many tiles the grid shows, which the image viewer steps through: a
  /// folded stack is one (#4184). The category counts and [photoTotal]'s
  /// pages still to come count every photo.
  int get photoCount => _tiles().length;

  /// How many photos the grid's view holds, pages not fetched yet included,
  /// so the image viewer counts the whole library rather than what has
  /// loaded (#3357). A search counts its matches the same way (#3523).
  /// Every view without [hasMore] has arrived whole. While the Quark is
  /// organizing dates the total is still the library's own.
  int get photoTotal {
    if (!hasMore) return photoCount;
    final matched = _matchedSearch;
    if (_showsRecent) return matched?.total ?? _recentTotal;
    final quarkTotal = matched?.total ?? _quarkTotal;
    // The web shows Quark photos whatever the category.
    return _shownCategory == PhotoCategory.all && !_isWeb
        ? quarkTotal + _deviceMatches.length
        : quarkTotal;
  }

  /// Which photos the grid shows.
  PhotoCategory get selectedCategory => _category;

  /// Whether the category picker has anything to pick between. The web
  /// cannot see device photos, so it shows Quark photos only. The categories
  /// filter the library, so they hide while an album or a smart album shows
  /// and come back,
  /// still on the category that was picked, with All photos.
  bool get showsCategories => !_isWeb && !_showsAlbum && _smartAlbum == null;

  /// Every category with its count, for the category picker.
  List<PhotoCategoryEntry> get categories {
    // The server's total covers pages not fetched yet; until it is known,
    // count what has arrived. Under the Favorites tab the listing is the
    // favorites, so the library keeps the count it had before.
    final quarkCount = _favoritesTab
        ? _libraryTotal
        : _quarkLoaded
        ? _quarkTotal
        : _quark.length;
    final deviceCount = _narrowsToQuark ? 0 : _mobile.length;
    return [
      PhotoCategoryEntry(
        id: PhotoCategory.all.name,
        label: 'All',
        count: quarkCount + deviceCount,
        icon: QuarkIcons.photo_library,
      ),
      PhotoCategoryEntry(
        id: PhotoCategory.quark.name,
        label: 'Quark',
        count: quarkCount,
        icon: QuarkIcons.cloud,
      ),
      PhotoCategoryEntry(
        id: PhotoCategory.mobile.name,
        label: 'Mobile',
        count: deviceCount,
        icon: QuarkIcons.smartphone,
      ),
      PhotoCategoryEntry(
        id: PhotoCategory.favorites.name,
        label: 'Favorites',
        count: _favoriteKeys.length,
        icon: QuarkIcons.star,
      ),
    ];
  }

  /// Whether the category picker is expanded.
  bool get categoriesExpanded => _categoriesExpanded;

  /// The grid density the user chose, before it is clamped to the width.
  int get columns => _columns;

  /// The field the grid orders photos by.
  PhotoSortField get sortField => _sortField;

  /// The direction [sortField] orders in.
  PhotoSortOrder get sortOrder => _sortOrder;

  /// Whether the showing album can take a cover and a custom order (#4194):
  /// an ordinary album, not Favorites, the inbox or a collection.
  bool get canArrange => selectedAlbum?.isArrangeable ?? false;

  /// Whether the showing album is in its custom order rather than
  /// [sortField] (#4194). The grid then has no month headers, and its
  /// photos can be dragged into a new order.
  bool get customOrder {
    final id = selectedAlbumId;
    return id != null &&
        canArrange &&
        AppSettings.instance.albumInCustomOrder(id);
  }

  /// The sort the showing album's items are asked for in: its custom order,
  /// or the grid's.
  (PhotoSortField, PhotoSortOrder) get _albumItemsOrder => customOrder
      ? (PhotoSortField.custom, PhotoSortOrder.asc)
      : (_sortField, _sortOrder);

  /// The file name search the grid is narrowed to, or empty for none.
  String get searchQuery => _query;

  /// What the grid is narrowed to (#3567): the account's favorites, its
  /// tags, and [searchQuery] as `q`. The Favorites tab is a category, not
  /// part of this.
  PhotoFilter get filter => _filter.copyWith(q: _query);

  /// Whether the grid is waiting on its listing after [setFilter] or the
  /// Favorites tab changed what it lists, rather than showing an empty one.
  bool get isRelisting => _relisting;

  /// Narrows the grid to [filter] (#3567). A change of favorites or tags
  /// empties the grid and lists the library, Recently added, the open album
  /// and any search again under it, in the sort already chosen; one of `q`
  /// alone is [setSearchQuery]. Device photos have no Quark record, so they
  /// cannot be starred or tagged, and either filter shows Quark photos only.
  Future<void> setFilter(PhotoFilter filter) async {
    final narrowing = PhotoFilter(
      favorites: filter.favorites,
      tagIds: filter.tagIds,
      kind: filter.kind,
    );
    if (narrowing == _filter) {
      setSearchQuery(filter.q);
      return;
    }
    _filter = narrowing;
    _query = filter.q.trim();
    _putRecent(null, _sortField, _sortOrder);
    _albumItems = null;
    _albumItemsSort = null;
    _albumError = null;
    await _relistLibrary();
  }

  /// Whether the grid is waiting on the Quark to answer for [searchQuery].
  bool get isSearching => _searchPending && _showsQuarkMatches;

  /// What kept the Quark from answering for [searchQuery], for the page to
  /// word, or null.
  Object? get searchError => _showsQuarkMatches ? _searchError : null;

  /// Whether the grid shows the Quark's answer to a search. An album,
  /// Recently deleted and the device's photos do not wait on it or fail with
  /// it; the library and Recently added both ask the Quark.
  bool get _showsQuarkMatches =>
      !_showsAlbum &&
      !_showsDeleted &&
      (_showsRecent || _isWeb || _shownCategory != PhotoCategory.mobile);

  /// Whether another page of Quark photos exists and the grid shows them.
  /// A search has one while the pages loaded so far are fewer than its
  /// match count (#3523).
  bool get hasMore {
    if (_showsAlbum || _showsDeleted) return false;
    if (!_showsRecent && !_isWeb && _shownCategory == PhotoCategory.mobile) {
      return false;
    }
    if (_query.isNotEmpty) {
      final results = _matchedSearch;
      return results != null && results.photos.length < results.total;
    }
    if (_showsRecent) return _recentLoaded && _recent.length < _recentTotal;
    return _quarkLoaded && _quark.length < _quarkTotal;
  }

  /// Whether the next page of Quark photos is in flight.
  bool get isLoadingMore => _isLoadingMore;

  /// Whether the last attempt to list Quark photos never reached the Quark.
  ///
  /// Without this the page would render "No photos yet", telling the user
  /// their library is empty when it is simply out of reach (#1637).
  /// While an album is showing, it is whether its items never reached the
  /// Quark.
  bool get quarkUnreachable {
    if (_showsRecent) {
      final error = _recentError;
      return error != null && isQuarkUnreachableError(error);
    }
    if (!_showsAlbum) return _quarkUnreachable;
    final error = _albumError;
    return error != null && isQuarkUnreachableError(error);
  }

  /// The Quark the app is pointed at, or null when none is chosen.
  String? get activeHost => _activeHost();

  /// Whether an upload is in flight.
  bool get isUploading => _isUploading;

  /// Whether the Quark listed more than one storage device at the last
  /// refresh, so an upload has a device to choose (#3194). Never for an
  /// account that is not an admin, whose uploads go to its home (#5140).
  bool get canChooseUploadDevice => _isAdmin() && _deviceCount > 1;

  /// Whether photos are being selected.
  bool get selectionMode => _selectionMode;

  /// The [PhotoItem.id]s in the selection.
  Set<String> get selectedIds => Set.unmodifiable(_selectedIds);

  /// How many tiles in the grid can currently be selected: loaded tiles that
  /// are not already in [addingToAlbum].
  int get selectablePhotoCount => _tiles()
      .where(
        (tile) =>
            !tile.photo.isPlaceholder &&
            !_albumMemberIds.contains(tile.photo.id),
      )
      .length;

  /// What a slideshow plays (#4179), in the grid's order: the selection
  /// while photos are selected, else every photo the grid shows.
  List<SlideshowPhoto> get slideshowPhotos => [
    for (final (:photo, members: _, expanded: _, first: _) in _tiles())
      if (!photo.isPlaceholder &&
          (!_selectionMode || _selectedIds.contains(photo.id)))
        SlideshowPhoto(
          id: photo.id,
          name: photo.name,
          relPath: photo.relPath,
          serial: photo.serial,
        ),
  ];

  /// Maps a grid tile index [tileIndex] to its index in [slideshowPhotos], or
  /// 0 when that tile is not in the slideshow (such as an unloaded
  /// placeholder).
  int slideshowIndexOfTile(int tileIndex) {
    final id = _tileAt(tileIndex)?.id;
    if (id == null) return 0;
    final index = slideshowPhotos.indexWhere((photo) => photo.id == id);
    return index < 0 ? 0 : index;
  }

  /// The bytes of one [slideshowPhotos] entry: a Quark preview, or the photo
  /// this device holds when it has no Quark path (#4358).
  Future<Uint8List?> loadSlideshowSlide(SlideshowPhoto photo) {
    if (photo.relPath != null) return loadQuarkSlide(photo);
    final asset = assetFor(photo.id);
    if (asset == null) return Future<Uint8List?>.value();
    return asset.originBytes;
  }

  /// The selected photos a collage or an animated GIF is made from (#4190):
  /// the Quark's, leaving out videos, in the order the grid shows them.
  List<MontagePhoto> get selectedMontagePhotos => [
    for (final photo in _selectedPhotos())
      if (photo.relPath case final relPath? when !photo.isVideo)
        MontagePhoto(relPath: relPath, serial: photo.serial, name: photo.name),
  ];

  /// Whether the selection holds a photo only the phone has, which the
  /// actions that need a Quark cannot take (#4154).
  bool get selectionHasDevicePhoto =>
      _selectedPhotos().any((photo) => photo.relPath == null);

  /// How many selected items are photos (not videos), for actions like
  /// Apply preset that only edit still photos (#4205).
  int get selectedPhotoCount =>
      _selectedPhotos().where((photo) => !photo.isVideo).length;

  /// Whether every selected photo is a favorite, so the selection's favorite
  /// action takes them out of Favorites instead. False with nothing selected.
  bool get selectionAllFavorites {
    final photos = _selectedPhotos();
    return photos.isNotEmpty && photos.every((p) => _isFavorite(p.id));
  }

  /// Whether an action on the whole selection is running. Its own changes
  /// arrive as events too, which the page leaves to the one reload the
  /// action ends with.
  bool get isActingOnSelection => _actingOnSelection;

  /// The album the selection is being added to, or null in plain selection.
  AlbumItem? get addingToAlbum => _addingToAlbum;

  /// The [PhotoItem.id]s of the photos [addingToAlbum] already holds, which
  /// the grid shows checked and the selection cannot take (#3361). Empty
  /// outside adding mode, and until the album's items have answered.
  Set<String> get albumMemberIds => Set.unmodifiable(_albumMemberIds);

  /// How the user's albums are ordered in [albums].
  AlbumSort get albumSort => _albumSort;

  /// The account's own album tree in display order: system albums and To-Do
  /// first, favorites leading them and To-Do after it (#978), then the user's
  /// in [albumSort] order, sub-albums included.
  List<AlbumItem> get albums {
    final order = albumOrder(_albumSort);
    final owned = _albums.where((a) => !a.isSharedWithMe);
    bool leads(PhotoAlbum a) => a.isSystemAlbum || a.isToDo;
    int rank(PhotoAlbum a) => a.isFavorites ? 0 : (a.isToDo ? 1 : 2);
    final system = owned.where(leads).toList()
      ..sort((a, b) => rank(a) - rank(b));
    return [
      for (final album in system) album.toAlbumItem(),
      for (final album in owned.where((a) => !leads(a)).toList()..sort(order))
        album.toAlbumItem(childOrder: order),
    ];
  }

  /// Albums other household members have shared with this account, in
  /// [albumSort] order (#1952).
  List<AlbumItem> get sharedAlbums {
    final order = albumOrder(_albumSort);
    final shared = _albums.where((a) => a.isSharedWithMe).toList()..sort(order);
    return [for (final album in shared) album.toAlbumItem()];
  }

  /// Whether there is no album tree to show yet: none has loaded, and the
  /// last visit left none.
  bool get albumsLoading => _albumsLoading;

  /// The ids of every expanded album.
  Set<int> get expandedAlbumIds => Set.unmodifiable(_expandedAlbumIds);

  /// Whether the sidebar's whole Albums section is open, as opposed to
  /// folded down to its header.
  bool get albumsSectionExpanded => _albumsSectionExpanded;

  /// The id of the album the grid shows, or null for All photos.
  int? get selectedAlbumId => _showsAlbum ? _albumId : null;

  /// The smart album selected, or null for All photos or an album (#4180).
  SmartAlbum? get smartAlbum => _smartAlbum;

  /// How many of the library's photos and videos are each kind of media, for
  /// the Media types section (#4178). Empty with no Quark.
  PhotoMediaTypeCounts get mediaTypeCounts => _mediaTypeCounts;

  /// The media type view showing, or null for none (#4178).
  PhotoMediaType? get mediaType => _filter.kind;

  /// The household's shared library as this account sees it (#4181). Off
  /// until the Quark has said, and with no Quark.
  SharedLibrary get sharedLibrary => _sharedLibrary;

  /// Whether the photo [id] is in the shared library.
  bool isInSharedLibrary(String id) {
    final photo = _byId(id);
    return photo != null && _isShared(photo);
  }

  /// The listing says so itself; an album's item is known by its path.
  bool _isShared(_Photo photo) =>
      photo.inSharedLibrary ||
      switch (photo.relPath) {
        final relPath? => _sharedLibrary.contains(photo.serial ?? '', relPath),
        null => false,
      };

  /// Whether the selection holds a photo that could go into the shared
  /// library, and one that could come out of it (#4181). A mixed selection
  /// can do either, each to its own photos.
  bool get canAddSelectedToShared => _canMoveSelected(add: true);
  bool get canRemoveSelectedFromShared => _canMoveSelected(add: false);

  bool _canMoveSelected({required bool add}) =>
      _sharedLibrary.enabled &&
      _selectedPhotos().any(
        (photo) => photo.relPath != null && _isShared(photo) != add,
      );

  /// How many photos Recently added holds, for its sidebar row, or null
  /// before the Quark has said.
  int? get recentlyAddedCount => _recentLoaded ? _recentTotal : null;

  /// Why Recently added could not be listed, for the page to word, while it
  /// shows and has nothing to keep on screen; null otherwise. Unreachable is
  /// [quarkUnreachable]'s.
  Object? get recentError =>
      _showsRecent && _recent.isEmpty && !quarkUnreachable
      ? _recentError
      : null;

  bool get _showsRecent => _smartAlbum == SmartAlbum.recentlyAdded;
  bool get _showsDeleted => _smartAlbum == SmartAlbum.recentlyDeleted;
  bool get _showsShared => _smartAlbum == SmartAlbum.sharedLibrary;

  /// The album the grid shows, or null for All photos, or while the tree has
  /// yet to load.
  PhotoAlbum? get selectedAlbum {
    final id = selectedAlbumId;
    return id == null ? null : albumById(id);
  }

  /// Whether any collection in the album tree chooses photos by tag (#4541).
  bool get hasTagRuleCollection {
    bool has(List<PhotoAlbum> albums) => albums.any(
      (album) => (album.rules?.tags.isNotEmpty ?? false) || has(album.children),
    );
    return has(_albums);
  }

  /// The showing album's own sub-albums in [albums] order, for the top of
  /// its view (#2591), or none for All photos.
  List<AlbumItem> get subAlbums {
    final id = selectedAlbumId;
    if (id == null) return const [];
    for (final (album, _) in AlbumItem.depthFirst(albums)) {
      if (album.id == id) return album.children;
    }
    return const [];
  }

  /// Whether the showing album's items are on their way.
  bool get albumLoading =>
      _showsAlbum && _albumItems == null && _albumError == null;

  /// Why the showing album's items could not be loaded, or null.
  Object? get albumError => _showsAlbum ? _albumError : null;

  /// The `?album=` value for what the grid shows, or null for All photos:
  /// the value the grid was asked for while it waits for a tree to resolve
  /// against, and the showing album's [albumLink] after. The page writes it
  /// back to the URL, so a link by id or in the wrong case, a rename, and a
  /// deletion all end on the canonical form, while a link the Quark could not
  /// be asked about yet stays as it was.
  String? get albumLink {
    final pending = _pendingLink;
    if (pending != null || _albumsLoading) return pending;
    final id = selectedAlbumId;
    return id == null ? null : albumLinkFor(id);
  }

  /// The `?album=` value naming the album [id].
  String albumLinkFor(int id) => link.albumLink(_albums, id);

  /// An album id nobody can find in a loaded tree falls back to All photos,
  /// so a stale link or a deleted album never strands the grid. A link still
  /// waiting for the first load counts as showing, so the grid waits with it;
  /// once that load has failed it does not, so the grid shows the library's
  /// own unreachable state rather than an album spinner that never ends.
  bool get _showsAlbum => _albumsLoading
      ? _albumId != null || _pendingLink != null
      : _albumId != null && albumById(_albumId!) != null;

  /// Reloads everything: the Quark photos loaded so far, at least the first
  /// page, the device photos, the favorites, and the album tree.
  ///
  /// The current lists stay in place until the new ones arrive, so a refresh
  /// never blanks the grid, and Quark photos already showing in this sort
  /// stay when the Quark cannot be asked for new ones (#1778). Keeping the
  /// pages already scrolled through means scrolling on never asks for one of
  /// them again (#3365).
  Future<void> refresh() async {
    final generation = ++_generation;
    _datesTimer?.cancel();
    // A page asked for under the last generation never lands, so it is
    // free to be asked for again.
    _quarkPagesInFlight.clear();
    _failedQuarkPages.clear();
    final noHost = _activeHost() == null;
    // Read before the requests, so an answer for a Quark, account or sort
    // left mid-request is not kept for the one that replaced it.
    final scope = _listCache.scope;
    final sort = _sortField;
    final order = _sortOrder;
    final filter = _filter;

    final Future<_QuarkPage?> quark = noHost
        ? Future.value()
        : _loadedQuarkPhotos(sort, order);
    final Future<int?> libraryTotal =
        !noHost &&
            _favoritesTab &&
            !filter.favorites &&
            _libraryTotalFilter != filter
        ? _getPhotos(
            offset: 0,
            limit: 1,
            sort: sort,
            order: order,
            filter: filter,
          ).then<int?>(
            (response) => response.total,
            onError: (Object _) => null,
          )
        : Future.value();
    final Future<_RecentPage?> recent = noHost
        ? Future.value()
        : _loadedRecentPhotos(sort, order);
    final mobile = _isWeb ? Future.value(const <_Photo>[]) : _devicePhotos();
    final favorites = noHost
        ? Future<Set<String>?>.value()
        : _listFavoriteKeys().then<Set<String>?>(
            (keys) => keys,
            onError: (Object _) => null,
          );
    final albums = loadAlbums();
    final albumItems = _loadAlbumItems();
    final search = _search();
    // Off to the side: it only decides whether Upload offers a choice of
    // device, so the grid never waits on it, and a listing that fails keeps
    // the last count.
    // Off to the side too: only the sidebar's Media types section reads it,
    // and one that fails keeps the last counts.
    if (!noHost) {
      unawaited(
        _getMediaTypeCounts().then((counts) {
          if (generation != _generation || isDisposed) return;
          _mediaTypeCounts = counts;
          notifyListeners();
        }, onError: (Object _) {}),
      );
      // And the shared library (#4181), which only adds a view and actions.
      unawaited(
        _getSharedLibrary().then((library) {
          if (generation != _generation || isDisposed) return;
          if (library == _sharedLibrary) return;
          _sharedLibrary = library;
          // Turned off, or this account taken out of it, while it showed.
          if (_showsShared && !library.enabled) return showSmartAlbum(null);
          notifyListeners();
        }, onError: (Object _) {}),
      );
    }
    if (!noHost && _countDevices) {
      unawaited(
        _listDevices().then((devices) {
          if (isDisposed || devices.length == _deviceCount) return;
          _deviceCount = devices.length;
          notifyListeners();
        }, onError: (Object _) {}),
      );
    }

    final quarkPage = await quark;
    final countedTotal = await libraryTotal;
    final recentPage = await recent;
    final mobilePhotos = await mobile;
    final favoriteKeys = await favorites;
    await albums;
    await albumItems;
    await search;
    if (generation != _generation || isDisposed) return;

    final sameScope = scope == _listCache.scope;
    _noHostSelected = noHost;
    _mobile = _sortDevicePhotos(mobilePhotos);
    if (favoriteKeys != null) {
      _favoriteKeys
        ..clear()
        ..addAll(favoriteKeys);
      if (sameScope) _listCache.putFavoriteKeys(favoriteKeys);
    }
    final error = quarkPage?.error;
    if (quarkPage == null) {
      // No host is a different state with its own UI, so nothing left over
      // from the host that was just removed may outlive it.
      _dropQuark();
      _libraryTotal = 0;
      _libraryTotalFilter = null;
      _mediaTypeCounts = PhotoMediaTypeCounts.empty;
      _sharedLibrary = const SharedLibrary.off();
    } else if (error == null || _quark.isEmpty || _quarkSort != (sort, order)) {
      _putQuark(quarkPage, sort, order, cache: sameScope);
    }
    if (countedTotal != null) {
      _libraryTotal = countedTotal;
      _libraryTotalFilter = filter;
    }
    _relisting = false;
    _putRecent(recentPage, sort, order);
    // While the Quark is still reading capture dates, ask again so the grid
    // re-sections once they land (#3356). A Quark that did not answer is left
    // to the next refresh rather than asked on a timer.
    if (error == null && _pendingDates > 0) {
      _datesTimer = Timer(_pendingDatesDelay, _relistForDates);
    }
    notifyListeners();
  }

  /// Asks for the Quark photos on screen again while it reads capture dates,
  /// so the grid re-sections as they land (#3356), and nothing else: the
  /// favorites and the album tree do not change with a date (#3365).
  ///
  /// Each listing reads another batch, so the count goes down until it is
  /// done. One that did not drop (a photo whose date cannot be read stays
  /// pending) stops the asking, and the next [refresh] starts it again.
  Future<void> _relistForDates() async {
    final generation = _generation;
    final scope = _listCache.scope;
    final sort = _sortField;
    final order = _sortOrder;
    final before = _pendingDates;
    final shown = _quark;
    final page = await _loadedQuarkPhotos(sort, order);
    if (generation != _generation || isDisposed || page.error != null) return;
    if (sort != _sortField || order != _sortOrder) return;
    // A page scrolled in meanwhile is kept, and the next relist covers it.
    if (identical(shown, _quark)) {
      _putQuark(page, sort, order, cache: scope == _listCache.scope);
    } else {
      _pendingDates = page.pendingDates;
      _quarkTimeline = page.months ?? _quarkTimeline;
    }
    if (_pendingDates > 0 && _pendingDates < before) {
      _datesTimer = Timer(_pendingDatesDelay, _relistForDates);
    }
    notifyListeners();
  }

  /// Shows [page] as the Quark photos in [sort] and [order], and, when it
  /// arrived without an error and [cache] says the Quark and account are
  /// still the ones asked, leaves its first page and on for the next visit
  /// (#1778).
  void _putQuark(
    _QuarkPage page,
    PhotoSortField sort,
    PhotoSortOrder order, {
    required bool cache,
  }) {
    final error = page.error;
    _slotQuark(page.total, page.runs);
    if (_listingFilter == _filter) {
      _libraryTotal = page.total;
      _libraryTotalFilter = error == null ? _filter : null;
    }
    // A failed listing keeps the months of the photos it keeps.
    if (error == null || _quarkSort != (sort, order)) {
      _quarkTimeline = page.months;
    }
    _quarkSort = (sort, order);
    _pendingDates = page.pendingDates;
    _folderFilter = page.folderFilter;
    _quarkLoaded = true;
    _quarkUnreachable = error != null && isQuarkUnreachableError(error);
    final first = page.runs.firstOrNull;
    // The cache is the whole library's, which a filtered listing is not.
    if (error == null &&
        cache &&
        _listingFilter.isEmpty &&
        first != null &&
        first.offset == 0) {
      _listCache.putPhotos(
        first.photos,
        total: page.total,
        sort: sort,
        order: order,
        pendingDates: page.pendingDates,
      );
    }
  }

  /// Shows [page] as Recently added in [sort] and [order]. Photos already
  /// showing in that order stay when the Quark could not be asked, the way
  /// the library's do; null, for no host, clears it.
  void _putRecent(
    _RecentPage? page,
    PhotoSortField sort,
    PhotoSortOrder order,
  ) {
    if (page == null) {
      _recent = const [];
      _recentSort = null;
      _recentTotal = 0;
      _recentLoaded = false;
      _recentError = null;
      return;
    }
    final error = page.error;
    _recentError = error;
    if (error != null && _recent.isNotEmpty && _recentSort == (sort, order)) {
      return;
    }
    _recent = page.photos.map(_Photo.fromWire).toList(growable: false);
    _recentSort = (sort, order);
    _recentTotal = page.total;
    _recentLoaded = error == null;
  }

  /// Forgets every slot of the library, its months and what its last
  /// listing said.
  void _dropQuark() {
    _quark = const [];
    _quarkPages.clear();
    _failedQuarkPages.clear();
    _quarkTimeline = null;
    _quarkSort = null;
    _quarkTotal = 0;
    _pendingDates = 0;
    _folderFilter = false;
    _quarkLoaded = false;
    _quarkUnreachable = false;
  }

  /// Lists the library again under [_listingFilter], which has just changed
  /// (#3567). What the last filter listed goes at once, so it never shows
  /// under the new one's name; the sort stays. A search asks again under it
  /// too, as part of the refresh.
  Future<void> _relistLibrary() {
    _dropQuark();
    _relisting = _activeHost() != null;
    _searchRequest++;
    _searchTimer?.cancel();
    _searchResults = null;
    _searchError = null;
    _searchPending =
        _query.isNotEmpty && _activeHost() != null && !_showsDeleted;
    notifyListeners();
    return refresh();
  }

  /// Lays the library out as [total] slots, filled from [runs] and a
  /// placeholder everywhere else, and records which pages that loaded.
  void _slotQuark(
    int total,
    List<({int offset, List<wire.PhotoItem> photos})> runs,
  ) {
    final slots = List<_Photo>.generate(total, _Photo.placeholder);
    _quarkPages.clear();
    _failedQuarkPages.clear();
    for (final (:offset, :photos) in runs) {
      _fillQuark(slots, offset, photos);
    }
    _quark = slots;
    _quarkTotal = total;
  }

  /// Puts [photos] in [slots] from [offset] on, as far as the slots go, and
  /// records each page they fill as loaded. Returns whether any slot was
  /// written.
  bool _fillQuark(List<_Photo> slots, int offset, List<wire.PhotoItem> photos) {
    final end = math.min(offset + photos.length, slots.length);
    for (var i = offset; i < end; i++) {
      slots[i] = _Photo.fromWire(photos[i - offset]);
    }
    for (var page = offset ~/ pageSize; page * pageSize < end; page++) {
      _quarkPages.add(page);
    }
    return end > offset;
  }

  /// Fetches the next page of Quark photos, if there is one and none is
  /// already in flight.
  ///
  /// Only a search (passing the query, stopping once the loaded matches reach
  /// the match count, #3523) and Recently added page this way. The library
  /// lays out every slot and loads the pages the grid shows (#4494), and
  /// album items are already on hand, so neither pages.
  Future<void> loadMoreQuarkPhotos() async {
    if (_showsAlbum || _showsDeleted || _isLoadingMore || _noHostSelected) {
      return;
    }
    final recent = _showsRecent;
    final matched = _matchedSearch;
    if (_query.isNotEmpty && matched == null) return;
    if (matched == null) {
      if (recent) return _loadMoreRecent();
      return;
    }
    final loaded = matched.photos.length;
    if (loaded >= matched.total) return;
    final generation = _generation;
    final request = _searchRequest;
    final query = _query;

    _isLoadingMore = true;
    notifyListeners();
    try {
      final response = recent
          ? await _getRecentPhotos(
              offset: loaded,
              limit: pageSize,
              sort: _sortField,
              order: _sortOrder,
              filter: _filter.copyWith(q: query),
            )
          : await _getPhotos(
              offset: loaded,
              limit: pageSize,
              sort: _sortField,
              order: _sortOrder,
              filter: _listingFilter.copyWith(q: query),
            );
      if (generation != _generation || isDisposed) return;
      final page = response.photos.map(_Photo.fromWire);
      if (request != _searchRequest ||
          _query != query ||
          _showsRecent != recent) {
        return;
      }
      final current = _searchResults;
      if (current == null ||
          current.query != query ||
          current.recent != recent) {
        return;
      }
      _searchResults = (
        query: query,
        recent: recent,
        photos: [...current.photos, ...page],
        total: response.total,
      );
    } catch (e) {
      debugPrint('[photos_controller.dart] Error loading more photos: $e');
    } finally {
      _isLoadingMore = false;
      notifyListeners();
    }
  }

  /// Fetches the next page of Recently added, the way [loadMoreQuarkPhotos]
  /// does for a search.
  Future<void> _loadMoreRecent() async {
    if (!_recentLoaded || _recent.length >= _recentTotal) return;
    final generation = _generation;
    final sort = _sortField;
    final order = _sortOrder;
    _isLoadingMore = true;
    notifyListeners();
    try {
      final response = await _getRecentPhotos(
        offset: _recent.length,
        limit: pageSize,
        sort: sort,
        order: order,
        filter: _filter,
      );
      if (generation != _generation || isDisposed) return;
      if (_recentSort != (sort, order)) return;
      _recent = [..._recent, ...response.photos.map(_Photo.fromWire)];
      _recentTotal = response.total;
    } catch (e) {
      debugPrint('[photos_controller.dart] Error loading more recent: $e');
    } finally {
      _isLoadingMore = false;
      notifyListeners();
    }
  }

  /// Fetches the page of the library holding the grid's tile at [index]
  /// when that tile is a slot not loaded yet (#4494). The grid calls this
  /// for each placeholder it builds, so scrolling or jumping anywhere loads
  /// what comes into view and nothing in between. While the scrubber is
  /// dragged it waits for the thumb to be let go.
  void loadTile(int index) {
    if (isDisposed) return;
    final photo = _tileAt(index);
    if (photo != null) _loadSlot(photo);
  }

  /// Fetches the page holding [photo]'s slot when it is a placeholder.
  Future<void> _loadSlot(_Photo photo) async {
    final slot = photo.slot;
    if (slot == null || _scrubbing) return;
    await _loadQuarkPage(slot ~/ pageSize);
  }

  /// Fetches the first photos of [month] of [timeline], for a row of the
  /// Months level, when they have not loaded.
  void loadMonth(PhotoTimelineMonth month) {
    if (isDisposed) return;
    final start = month.startIndex;
    if (start != null) {
      final visible = _visible();
      final shown = month.count < _monthPhotos ? month.count : _monthPhotos;
      final last = math.min(start + shown, visible.length) - 1;
      for (final i in [start, last]) {
        if (i >= 0 && i < visible.length) _loadSlot(visible[i]);
      }
      return;
    }
    _loadMonthsWhere((m) => m.year == month.year && m.month == month.month);
  }

  /// Fetches the first photos of [year], for its cover in the Years level,
  /// when none have loaded.
  void loadYear(int year) {
    if (isDisposed) return;
    _loadMonthsWhere((m) => m.year == year);
  }

  /// Fetches the page holding the first photo of the first month [test]
  /// picks, and the next one when that month runs on into it.
  void _loadMonthsWhere(
    bool Function(({int year, int month, int count})) test,
  ) {
    final visible = _visible();
    var start = 0;
    for (final month in _visibleMonths(visible)) {
      if (test(month)) {
        final shown = month.count < _monthPhotos ? month.count : _monthPhotos;
        final last = math.min(start + shown, visible.length) - 1;
        for (final i in [start, last]) {
          if (i >= 0 && i < visible.length) _loadSlot(visible[i]);
        }
        return;
      }
      start += month.count;
    }
  }

  /// Fetches page [page] of the library into its slots, unless it has loaded,
  /// failed since the last refresh, or is on its way.
  Future<void> _loadQuarkPage(int page) async {
    if (isDisposed ||
        _quarkPages.contains(page) ||
        _failedQuarkPages.contains(page)) {
      return;
    }
    return _quarkPagesInFlight[page] ??= _fetchQuarkPage(page);
  }

  Future<void> _fetchQuarkPage(int page) async {
    final generation = _generation;
    final sort = _sortField;
    final order = _sortOrder;
    var mutated = false;
    var totalChanged = false;
    try {
      final response = await _getPhotos(
        offset: page * pageSize,
        limit: pageSize,
        sort: sort,
        order: order,
        filter: _listingFilter,
      );
      if (generation != _generation || isDisposed) return;
      if (_quarkSort != (sort, order)) return;
      _quarkPages.add(page);
      totalChanged = response.total != _quarkTotal;
      final offset = page * pageSize;
      final slots = [..._quark];
      if (_fillQuark(slots, offset, response.photos)) {
        _quark = slots;
        _sparseLoadVersion++;
        _lastSparseLoadOffset = offset;
        mutated = true;
      }
      if (response.pendingDates != _pendingDates) {
        _pendingDates = response.pendingDates;
        mutated = true;
      }
    } catch (e) {
      debugPrint('[photos_controller.dart] Error loading page $page: $e');
      if (generation == _generation && !isDisposed) {
        _failedQuarkPages.add(page);
      }
    } finally {
      if (generation == _generation) _quarkPagesInFlight.remove(page);
      if (mutated && generation == _generation && !isDisposed) {
        notifyListeners();
      }
    }
    if (totalChanged && generation == _generation && !isDisposed) {
      _libraryTotalFilter = null;
      unawaited(refresh());
    }
  }

  /// The thumb of the timeline scrubber is being dragged: the pages the grid
  /// passes on its way are not worth fetching.
  void beginScrub() => _scrubbing = true;

  /// The thumb was let go: the grid rebuilds, and the slots it lands on ask
  /// for their pages.
  void endScrub() {
    _scrubbing = false;
    notifyListeners();
  }

  /// Where the photo at [index] of [timeline]'s count sits in the grid: the
  /// index of the tile showing it, or of the stack it is folded into.
  int tileOfPhoto(int index) {
    final tiles = _tiles();
    var low = 0;
    var high = tiles.length - 1;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      if (tiles[mid].first <= index) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return math.max(0, low);
  }

  /// The month [timeline] puts the photo at [index] of its count in, or
  /// null past its end, for zooming out to where the grid is.
  ({int year, int month})? monthOfPhoto(int index) => _monthOfIndex()(index);

  /// Where the first photo of [month] in [year], or of [year] with no
  /// month, sits in [timeline]'s count, or null when it holds none. Pass
  /// [occurrence] when a month or year repeats (such as under All photos).
  int? firstPhotoOf({required int year, int? month, int occurrence = 0}) {
    var start = 0;
    var seen = 0;
    int? prevYear;
    for (final m in _visibleMonths(_visible())) {
      final matches = month != null
          ? (m.year == year && m.month == month)
          : (m.year == year && prevYear != year);
      if (matches) {
        if (seen == occurrence) return start;
        seen++;
      }
      prevYear = m.year;
      start += m.count;
    }
    return null;
  }

  /// Which photo of [timeline]'s count the grid's tile at [index] shows
  /// first, for the scrubber to place its thumb by.
  int photoOfTile(int index) {
    final tiles = _tiles();
    if (tiles.isEmpty) return 0;
    return tiles[index.clamp(0, tiles.length - 1)].first;
  }

  /// Fetches page by page, in [sort] and [order], the stretches of the
  /// library the grid has loaded in them now, or only the first page when it
  /// holds none, at most [maxListing] photos per request, and under a date
  /// sort the Quark's count of it per month, when it did not all arrive.
  /// Keeping what was loaded means scrolling back never asks for it again
  /// (#3365).
  Future<_QuarkPage> _loadedQuarkPhotos(
    PhotoSortField sort,
    PhotoSortOrder order,
  ) async {
    final pages = _quarkSort == (sort, order) ? {..._quarkPages, 0} : {0};
    final filter = _listingFilter;
    Future<PhotoTimelineResponse?> askTimeline() => sort == PhotoSortField.name
        ? Future.value()
        : _getPhotoTimeline(sort: sort, order: order, filter: filter).then(
            (months) => months,
            onError: (Object e) {
              debugPrint('[photos_controller.dart] Error loading timeline: $e');
              return null;
            },
          );
    // The months are only asked for a library the grid cannot hold whole:
    // beside the listing when the last one was that big, after it otherwise.
    // One that arrives whole is counted from its own dates.
    final early = _quarkTotal > pageSize ? askTimeline() : null;
    final runs = <({int offset, List<wire.PhotoItem> photos})>[];
    try {
      wire.PaginatedPhotosResponse? response;
      for (final (:first, :last) in _pageRuns(pages)) {
        final photos = <wire.PhotoItem>[];
        final offset = first * pageSize;
        final want = (last + 1) * pageSize - offset;
        do {
          response = await _getPhotos(
            offset: offset + photos.length,
            limit: math.min(maxListing, want - photos.length),
            sort: sort,
            order: order,
            filter: filter,
          );
          photos.addAll(response.photos);
        } while (response.photos.isNotEmpty &&
            photos.length < math.min(want, response.total - offset));
        runs.add((offset: offset, photos: photos));
        if (offset + photos.length >= response.total) break;
      }
      final loaded = runs.fold(0, (n, run) => n + run.photos.length);
      final months = loaded < response!.total
          ? await (early ?? askTimeline())
          : null;
      return (
        runs: runs,
        months: months?.months,
        total: response.total,
        pendingDates: response.pendingDates,
        folderFilter: response.folderFilter,
        error: null,
      );
    } catch (e) {
      debugPrint('[photos_controller.dart] Error loading photos: $e');
      return (
        runs: const <({int offset, List<wire.PhotoItem> photos})>[],
        months: null,
        total: 0,
        pendingDates: 0,
        folderFilter: false,
        error: e,
      );
    }
  }

  /// Lists Recently added: as many as it holds in [sort] and [order] now,
  /// the first page otherwise, at most [maxListing] per request. A failure
  /// comes back as the page's error rather than thrown.
  Future<_RecentPage> _loadedRecentPhotos(
    PhotoSortField sort,
    PhotoSortOrder order,
  ) async {
    final want = _recentSort == (sort, order)
        ? math.max(pageSize, _recent.length)
        : pageSize;
    final photos = <wire.PhotoItem>[];
    try {
      wire.PaginatedPhotosResponse response;
      do {
        response = await _getRecentPhotos(
          offset: photos.length,
          limit: math.min(maxListing, want - photos.length),
          sort: sort,
          order: order,
          filter: _filter,
        );
        photos.addAll(response.photos);
      } while (response.photos.isNotEmpty &&
          photos.length < math.min(want, response.total));
      return (photos: photos, total: response.total, error: null);
    } catch (e) {
      debugPrint('[photos_controller.dart] Error loading recent photos: $e');
      return (photos: const <wire.PhotoItem>[], total: 0, error: e);
    }
  }

  /// [pages] as runs of consecutive page numbers, in order.
  static List<({int first, int last})> _pageRuns(Set<int> pages) {
    final sorted = pages.toList()..sort();
    final runs = <({int first, int last})>[];
    for (final page in sorted) {
      final last = runs.lastOrNull;
      if (last != null && last.last + 1 == page) {
        runs.last = (first: last.first, last: page);
      } else {
        runs.add((first: page, last: page));
      }
    }
    return runs;
  }

  Future<List<_Photo>> _devicePhotos() async {
    try {
      final assets = await _loadDeviceAssets();
      return assets.map(_Photo.fromAsset).toList(growable: false);
    } catch (e) {
      debugPrint('[photos_controller.dart] Error loading device photos: $e');
      return const [];
    }
  }

  /// Applies [_sortField]/[_sortOrder] to device photos, which never go
  /// through the sorted Quark endpoints (#2509).
  ///
  /// A device photo carries no real filename ([_Photo.fromAsset] uses the
  /// asset id as a placeholder), so [PhotoSortField.name] has nothing
  /// meaningful to sort by and leaves the device's own order in place. Both
  /// date sorts order by the asset's creation time, which is when the device
  /// took or saved it.
  List<_Photo> _sortDevicePhotos(List<_Photo> photos) {
    if (_sortField == PhotoSortField.name) return photos;
    final ascending = _sortOrder == PhotoSortOrder.asc;
    final sorted = [...photos];
    sorted.sort((a, b) {
      final at =
          a.asset?.createDateTime ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bt =
          b.asset?.createDateTime ?? DateTime.fromMillisecondsSinceEpoch(0);
      final cmp = at.compareTo(bt);
      return ascending ? cmp : -cmp;
    });
    return sorted;
  }

  /// The device's own photos, from its "All" album. Empty anywhere but
  /// Android and iOS, and wherever the user has not granted access.
  static Future<List<AssetEntity>> deviceAssets() async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return const [];
    }
    final permission = await PhotoManager.requestPermissionExtend();
    if (!permission.isAuth) return const [];
    final paths = await PhotoManager.getAssetPathList(
      onlyAll: true,
      type: RequestType.image,
    );
    if (paths.isEmpty) return const [];
    return paths.first.getAssetListPaged(page: 0, size: deviceAssetPageSize);
  }

  static String? _appActiveHost() => AppSettings.instance.activeHost;

  List<_Photo> _visible() {
    if (_showsAlbum) {
      final items = _albumItems ?? const <_Photo>[];
      return _albumItemsQuery.isEmpty ? _matching(items) : items;
    }
    if (_showsRecent) return _quarkMatches(_recent);
    final quark = _quarkMatches(_quark);
    if (_isWeb) return quark;
    // The Quark lists Favorites itself (#3567); device photos cannot be
    // starred.
    return switch (_shownCategory) {
      PhotoCategory.quark || PhotoCategory.favorites => quark,
      PhotoCategory.mobile => _deviceMatches,
      PhotoCategory.all => [...quark, ..._deviceMatches],
    };
  }

  /// The device's photos matching [_query], or none while a favorites or
  /// tag filter is on: they have no Quark record to carry either (#3567).
  List<_Photo> get _deviceMatches =>
      _narrowsToQuark ? const [] : _matching(_mobile);

  /// Whether [_filter] asks for something only a Quark photo can have.
  bool get _narrowsToQuark =>
      _filter.favorites || _filter.tagIds.isNotEmpty || _filter.kind != null;

  /// Whether the Favorites tab narrows the library's listing.
  bool get _favoritesTab =>
      !_isWeb && _shownCategory == PhotoCategory.favorites;

  /// The category the grid shows: the one picked, except that the Shared
  /// library view is always the Quark's photos (#4181).
  PhotoCategory get _shownCategory =>
      _showsShared ? PhotoCategory.quark : _category;

  /// What the library is listed through: [_filter], and the account's
  /// favorites under the Favorites tab or the shared library in its own
  /// view (#4181), each of which pages through the whole library that way
  /// rather than through the pages already loaded.
  PhotoFilter get _listingFilter => _favoritesTab || _showsShared
      ? _filter.copyWith(
          favorites: _favoritesTab || _filter.favorites,
          shared: _showsShared,
        )
      : _filter;

  /// What the grid draws, in order: [_visible] with each run of a stack's
  /// photos folded into one tile showing its pick (#4184). An open stack is
  /// a tile per photo, each knowing its stack, so any of them folds it back.
  /// A stack the user unstacked, or every stack with stacking off, is its
  /// photos. The Quark sends a stack's photos together, so a run is the whole
  /// stack once its pages have loaded.
  ///
  /// The scrubber asks on every frame of a scroll, so the tiles are kept
  /// until the controller next notifies, and while the lists they come from
  /// are the same lists.
  List<_Tile> _tiles() {
    final key = (
      _quark,
      _recent,
      _mobile,
      _albumItems,
      _searchResults,
      _category,
      _query,
      _showsAlbum,
      _showsRecent,
    );
    final cached = _tileCache;
    if (cached != null && cached.key == key) return cached.tiles;
    final tiles = _buildTiles();
    _tileCache = (key: key, tiles: tiles);
    return tiles;
  }

  ({Object key, List<_Tile> tiles})? _tileCache;

  @override
  void notifyListeners() {
    _tileCache = null;
    super.notifyListeners();
  }

  List<_Tile> _buildTiles() {
    final photos = _visible();
    final unstacked = AppSettings.instance.unstackedPhotoStacks.value;
    final tiles = <_Tile>[];
    for (var start = 0; start < photos.length;) {
      final stackId = photos[start].stackId;
      var end = start + 1;
      if (_stacking && stackId != null && !unstacked.contains(stackId)) {
        while (end < photos.length && photos[end].stackId == stackId) {
          end++;
        }
      }
      final first = start;
      final run = photos.sublist(start, end);
      start = end;
      if (run.length < 2) {
        tiles.add((
          photo: run.single,
          members: const [],
          expanded: false,
          first: first,
        ));
      } else if (_expandedStacks.contains(stackId)) {
        tiles.addAll([
          for (final (i, photo) in run.indexed)
            (photo: photo, members: run, expanded: true, first: first + i),
        ]);
      } else {
        final pick = AppSettings.instance.photoStackPicks.value[stackId];
        tiles.add((
          photo: run.firstWhere((p) => p.id == pick, orElse: () => run.first),
          members: run,
          expanded: false,
          first: first,
        ));
      }
    }
    return tiles;
  }

  /// The photo the grid's tile at [index] shows, or null past either end.
  _Photo? _tileAt(int index) {
    final tiles = _tiles();
    return index < 0 || index >= tiles.length ? null : tiles[index].photo;
  }

  /// The tile showing [id], open or folded, or null when it shows none.
  _Tile? _tileOf(String id) {
    for (final tile in _tiles()) {
      if (tile.photo.id == id) return tile;
    }
    return null;
  }

  /// The [photos] whose name contains [_query], whatever its case.
  List<_Photo> _matching(List<_Photo> photos) {
    if (_query.isEmpty) return photos;
    final query = _query.toLowerCase();
    return [
      for (final photo in photos)
        if (photo.searchName.toLowerCase().contains(query)) photo,
    ];
  }

  /// The Quark photos matching [_query]: the Quark's own answer once it has
  /// one for the active scope (library or Recently added), and until then the
  /// matches among the last answer for that scope or, with none, the pages
  /// loaded so far.
  List<_Photo> _quarkMatches(List<_Photo> fallback) {
    final results = _searchResults;
    if (results == null || results.recent != _showsRecent) {
      return _matching(fallback);
    }
    return results.query == _query ? results.photos : _matching(results.photos);
  }

  _Photo? _byId(String id) {
    for (final photo in [
      ..._quark,
      ..._mobile,
      ...?_albumItems,
      ...?_searchResults?.photos,
      ..._recent,
    ]) {
      if (photo.id == id) return photo;
    }
    return null;
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _datesTimer?.cancel();
    super.dispose();
  }

  /// Narrows the grid to photos whose file name, caption or one of the
  /// account's tags contains [text], or shows everything again when it is
  /// blank (#2059, #4176).
  ///
  /// What is on hand narrows at once, by file name. The library's matches
  /// are then asked of the photos list, once typing has paused for the
  /// search delay: the first page is shown, and scrolling loads the rest
  /// (#3523). An open album asks for its items again with the text, since
  /// only the Quark knows the captions.
  void setSearchQuery(String text) {
    final query = text.trim();
    if (query == _query) return;
    _query = query;
    _searchError = null;
    _searchRequest++;
    _searchTimer?.cancel();
    if (query.isEmpty) _searchResults = null;
    _searchPending =
        query.isNotEmpty &&
        _activeHost() != null &&
        !_showsDeleted &&
        !_showsAlbum;
    if (_searchPending) {
      _searchTimer = Timer(_searchDelay, _search);
    } else if (_showsAlbum && _albumItemsQuery != query) {
      _searchTimer = Timer(_searchDelay, () => unawaited(_loadAlbumItems()));
    }
    notifyListeners();
  }

  /// Drops search results belonging to another scope (library vs Recently
  /// added) and re-runs the search for the current scope when needed.
  void _restartSearch() {
    if (_query.isEmpty) return;
    _searchError = null;
    _searchRequest++;
    _searchTimer?.cancel();
    _searchResults = null;
    _searchPending = _showsQuarkMatches && _activeHost() != null;
    if (_searchPending) unawaited(_search());
  }

  /// Asks the photos list for the first page of photos matching [_query].
  ///
  /// The list returns images only, already in [_sortField]/[_sortOrder], so
  /// the page is kept as it arrived. When the ask fails, matches already
  /// showing for the same query stay, the way the grid survives a failed
  /// [refresh]; with none to keep, [searchError] says why.
  Future<void> _search() async {
    final query = _query;
    final recent = _showsRecent;
    if (query.isEmpty || _activeHost() == null || _showsDeleted) return;
    final request = ++_searchRequest;
    try {
      final response = recent
          ? await _getRecentPhotos(
              filter: _filter.copyWith(q: query),
              offset: 0,
              limit: pageSize,
              sort: _sortField,
              order: _sortOrder,
            )
          : await _getPhotos(
              filter: _listingFilter.copyWith(q: query),
              offset: 0,
              limit: pageSize,
              sort: _sortField,
              order: _sortOrder,
            );
      if (request != _searchRequest || isDisposed) return;
      _searchResults = (
        query: query,
        recent: recent,
        photos: response.photos.map(_Photo.fromWire).toList(growable: false),
        total: response.total,
      );
      _searchError = null;
    } catch (e) {
      debugPrint('[photos_controller.dart] Error searching photos: $e');
      if (request != _searchRequest || isDisposed) return;
      if (_searchResults?.query != query || _searchResults?.recent != recent) {
        _searchResults = null;
        _searchError = e;
      }
    }
    _searchPending = false;
    notifyListeners();
  }

  /// Shows [category], and folds the category picker away. Going into or
  /// out of Favorites lists the library again, since the Quark lists the
  /// favorites (#3567).
  Future<void> selectCategory(PhotoCategory category) async {
    final listing = _listingFilter;
    _category = category;
    _categoriesExpanded = false;
    if (_listingFilter != listing) return _relistLibrary();
    notifyListeners();
  }

  /// Expands or folds the category picker.
  void toggleCategoriesExpanded() {
    _categoriesExpanded = !_categoriesExpanded;
    notifyListeners();
  }

  /// Sets the grid density.
  void setColumns(int columns) {
    _columns = columns;
    notifyListeners();
  }

  /// Sets the sort field and order together and reloads every visible list in
  /// the new order (#2509). An album in its custom order leaves it for this
  /// sort; the order is kept for when it comes back (#4194).
  Future<void> setSort(PhotoSortField field, PhotoSortOrder order) async {
    final albumId = selectedAlbumId;
    final leavesCustom = customOrder;
    if (leavesCustom) {
      await AppSettings.instance.setAlbumCustomOrder(albumId!, false);
    }
    if (!leavesCustom && field == _sortField && order == _sortOrder) return;
    _sortField = field;
    _sortOrder = order;
    // Refresh asks the photos list for this order. A failed ask keeps the
    // pages already showing.
    await AppSettings.instance.setPhotoSort(field, order);
    notifyListeners();
    await refresh();
  }

  /// Shows the showing album in its custom order (#4194), the order its
  /// photos were dragged into, and reloads it. Does nothing outside an
  /// album that has one.
  Future<void> showCustomOrder() async {
    final albumId = selectedAlbumId;
    if (albumId == null || !canArrange || customOrder) return;
    await AppSettings.instance.setAlbumCustomOrder(albumId, true);
    notifyListeners();
    await _loadAlbumItems();
  }

  /// Makes the Quark photo [id] the showing album's cover (#4194), and
  /// reloads the tree so every place the album is shown follows. Throws
  /// what the Quark threw.
  Future<void> makeCover(String id) async {
    final albumId = selectedAlbumId;
    final photo = _byId(id);
    final relPath = photo?.relPath;
    if (albumId == null || relPath == null) return;
    await _setAlbumCover(
      albumId,
      deviceSerial: photo!.serial ?? '',
      relPath: relPath,
    );
    await loadAlbums();
  }

  /// Moves the photo [id] to where [targetId] sits in the showing album's
  /// custom order, shifting the photos between them along, and saves the
  /// order (#4194). The grid shows the move at once; a save that fails
  /// puts the order back and throws what the Quark threw.
  Future<void> movePhoto(String id, String targetId) async {
    final albumId = selectedAlbumId;
    final items = _albumItems;
    if (albumId == null || items == null || !customOrder) return;
    final from = items.indexWhere((photo) => photo.id == id);
    final to = items.indexWhere((photo) => photo.id == targetId);
    if (from < 0 || to < 0 || from == to) return;
    final moved = [...items];
    moved.insert(to, moved.removeAt(from));
    final shown = _albumItems = List.unmodifiable(moved);
    notifyListeners();
    try {
      await _reorderAlbum(albumId, [
        for (final photo in moved) ?_albumItemIds[photo.id],
      ]);
    } catch (_) {
      // Unless the grid has moved on to another album or listing since.
      if (identical(_albumItems, shown)) {
        _albumItems = items;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// Reorders the sidebar's albums by [sort] and persists the choice. The
  /// albums are already loaded, so nothing is fetched (#2510).
  Future<void> setAlbumSort(AlbumSort sort) async {
    if (sort == _albumSort) return;
    _albumSort = sort;
    notifyListeners();
    await AppSettings.instance.setAlbumSort(sort);
  }

  /// Flips whether the Quark photo [id] is a favorite, then reloads the album
  /// tree so the Favorites album's count follows, and the grid too when it
  /// lists favorites. Device photos cannot be favorited and are ignored.
  /// Throws what the Quark threw.
  Future<void> toggleFavorite(String id) async {
    final photo = _byId(id);
    final relPath = photo?.relPath;
    if (photo == null || relPath == null) return;
    final serial = photo.serial ?? '';
    final isFavorite = await _toggleFavorite(
      relPath: relPath,
      serial: serial.isNotEmpty ? serial : null,
    );
    // The Favorites album is the starred photos, so its kept items are stale.
    for (final album in _albums) {
      if (album.isFavorites) _albumsCache.dropItems(album.id);
    }
    _setFavorite(id, isFavorite);
    notifyListeners();
    await _reloadForFavorites();
  }

  /// Reloads what a change of stars leaves stale: the album tree, for the
  /// Favorites album's count, or everything when the grid lists favorites,
  /// which the Quark narrowed to the stars it had (#3567).
  Future<void> _reloadForFavorites() =>
      _listingFilter.favorites ? refresh() : loadAlbums();

  /// Whether the grid folds bursts and RAW+JPEG pairs into one tile (#4184).
  bool get stacking => _stacking;

  /// Turns stacking on or off, for this device from now on (#4184).
  Future<void> setStacking(bool enabled) async {
    _stacking = enabled;
    notifyListeners();
    await AppSettings.instance.setStackPhotos(enabled);
  }

  /// The stack the tile showing [id] stands for, or null for a photo in
  /// none (#4184): how many photos it holds, whether it is open, and whether
  /// [id] is the photo its folded tile shows.
  ({int count, bool expanded, bool isPick})? stackOf(String id) {
    final tile = _tileOf(id);
    if (tile == null || tile.members.isEmpty) return null;
    final pick = AppSettings.instance.photoStackPicks.value[tile.photo.stackId];
    final isPick = tile.members.any((p) => p.id == pick)
        ? pick == id
        : tile.members.first.id == id;
    return (
      count: tile.members.length,
      expanded: tile.expanded,
      isPick: isPick,
    );
  }

  /// Opens the stack the tile showing [id] stands for, every photo its own
  /// tile, or folds it back up when it is open (#4184).
  void toggleStack(String id) {
    final stackId = _tileOf(id)?.photo.stackId;
    if (stackId == null) return;
    if (!_expandedStacks.remove(stackId)) _expandedStacks.add(stackId);
    notifyListeners();
  }

  /// Shows the photos of the stack [id] is in as separate photos from now
  /// on (#4184).
  Future<void> unstack(String id) async {
    final stackId = _tileOf(id)?.photo.stackId;
    if (stackId == null) return;
    _expandedStacks.remove(stackId);
    await AppSettings.instance.unstackPhotos(stackId);
    notifyListeners();
  }

  /// Makes [id] the photo its stack's tile shows, and folds the stack
  /// (#4184).
  Future<void> choosePick(String id) async {
    final stackId = _tileOf(id)?.photo.stackId;
    if (stackId == null) return;
    _expandedStacks.remove(stackId);
    await AppSettings.instance.setPhotoStackPick(stackId, id);
    notifyListeners();
  }

  /// Selects every photo of the stack the tile showing [id] stands for,
  /// folded ones included, so an action on the selection reaches them all
  /// (#4184).
  void selectAllInStack(String id) {
    final members = _tileOf(id)?.members ?? const <_Photo>[];
    if (members.isEmpty) return;
    _startSelecting();
    _selectedIds.addAll(
      members.map((p) => p.id).where((id) => !_albumMemberIds.contains(id)),
    );
    _selectionAnchor = id;
    notifyListeners();
  }

  /// Starts selecting photos, with nothing selected. With [addingTo], the
  /// selection is headed for that album, and the grid switches to All photos
  /// to pick from until the selection is added or canceled. The photos
  /// already in that album are marked and cannot be picked
  /// ([albumMemberIds]): from the album's items when it was showing unfiltered,
  /// else from the Quark.
  void enterSelectionMode({AlbumItem? addingTo}) {
    final showing =
        addingTo != null && addingTo.id == _albumId && _filter.isEmpty
        ? _albumItems
        : null;
    final listing = _listingFilter;
    // Photos are picked for an album from All photos.
    if (addingTo != null) {
      _albumId = null;
      _smartAlbum = null;
    }
    _selectionMode = true;
    _zoomLevel = PhotoZoomLevel.days;
    _addingToAlbum = addingTo;
    _albumMemberIds = {...?showing?.map((photo) => photo.id)};
    _selectedIds.clear();
    _selectionAnchor = null;
    notifyListeners();
    if (_listingFilter != listing) unawaited(_relistLibrary());
    if (addingTo != null && showing == null) {
      unawaited(_loadAlbumMembers(addingTo));
    }
  }

  /// Asks the Quark which photos [album] holds, for [albumMemberIds]. A
  /// failure marks none, and the Quark's idempotent add stays the guard.
  Future<void> _loadAlbumMembers(AlbumItem album) async {
    try {
      final items = await _listAlbumItems(album.id);
      if (isDisposed || _addingToAlbum != album) return;
      _albumMemberIds = {
        for (final item in items) _Photo.fromAlbumItem(item).id,
      };
      _selectedIds.removeAll(_albumMemberIds);
      notifyListeners();
    } catch (e) {
      debugPrint('[photos_controller.dart] Error loading album members: $e');
    }
  }

  /// Stops selecting photos and forgets the selection. When the selection was
  /// headed for an album, the grid goes back to that album.
  void exitSelectionMode() {
    final returnTo = _addingToAlbum;
    _selectionMode = false;
    _addingToAlbum = null;
    _albumMemberIds = const {};
    _selectedIds.clear();
    _selectionAnchor = null;
    _dragBase = null;
    notifyListeners();
    if (returnTo != null) unawaited(showAlbum(returnTo.id));
  }

  /// Adds [id] to the selection, or takes it out. A photo the album being
  /// added to already holds stays out.
  void toggleSelection(String id) {
    if (_albumMemberIds.contains(id) || _Photo.isPlaceholderId(id)) return;
    if (!_selectedIds.remove(id)) _selectedIds.add(id);
    _selectionAnchor = id;
    notifyListeners();
  }

  /// Selects every photo the grid shows, but those the album being added to
  /// already holds.
  void selectAll() {
    _selectedIds.addAll(
      _tiles()
          .map((tile) => tile.photo)
          .where((photo) => !photo.isPlaceholder)
          .map((photo) => photo.id)
          .where((id) => !_albumMemberIds.contains(id)),
    );
    notifyListeners();
  }

  /// Clears the selection but keeps selecting.
  void deselectAll() {
    _selectedIds.clear();
    _selectionAnchor = null;
    notifyListeners();
  }

  /// What a long press does: starts selecting if nothing is being selected,
  /// then toggles [id].
  void selectFromLongPress(String id) {
    _startSelecting();
    toggleSelection(id);
  }

  /// What a shift-click does (#4171): adds every photo from the last one
  /// picked to [id], in the grid's order, to the selection, with one
  /// rebuild however many there are. With nothing picked yet, or the last
  /// one no longer in the grid, it starts selecting at [id] alone. A range
  /// only covers loaded photos, and never takes one the album being added
  /// to holds.
  void selectRangeTo(String id) {
    _startSelecting();
    final ids = [for (final tile in _tiles()) tile.photo.id];
    final to = ids.indexOf(id);
    if (_Photo.isPlaceholderId(id)) return;
    final from = _selectionAnchor == null ? -1 : ids.indexOf(_selectionAnchor!);
    if (to < 0) return;
    final (start, end) = from < 0
        ? (to, to)
        : from < to
        ? (from, to)
        : (to, from);
    _selectedIds.addAll(
      ids
          .sublist(start, end + 1)
          .where(
            (id) =>
                !_albumMemberIds.contains(id) && !_Photo.isPlaceholderId(id),
          ),
    );
    _selectionAnchor = id;
    notifyListeners();
  }

  /// Starts a drag across the grid (#4171), a mouse's rubber band or a
  /// finger's swipe after a long press. Starts selecting if nothing is.
  /// Until [endDragSelection], each [updateDragSelection] adds the photos
  /// the drag covers to what was selected now.
  void beginDragSelection() {
    _startSelecting();
    _dragBase = {..._selectedIds};
  }

  /// The photos the running drag covers now, all of them rather than what
  /// changed, so a drag that turns back gives back what it no longer
  /// covers. What was selected before the drag stays. Rebuilds only when
  /// the selection changed, and does nothing without a drag running.
  void updateDragSelection(Iterable<String> ids) {
    final base = _dragBase;
    if (base == null) return;
    final next = {
      ...base,
      ...ids.where(
        (id) => !_albumMemberIds.contains(id) && !_Photo.isPlaceholderId(id),
      ),
    };
    if (next.length == _selectedIds.length && next.containsAll(_selectedIds)) {
      return;
    }
    _selectedIds
      ..clear()
      ..addAll(next);
    if (ids.isNotEmpty) _selectionAnchor = ids.last;
    notifyListeners();
  }

  /// Ends the running drag, keeping what it selected.
  void endDragSelection() => _dragBase = null;

  /// Whether photos are being carried out of the grid to an album (#5876).
  bool get isCarryingPhotos => _carryingPhotos;

  /// Photos were picked up in the grid.
  void beginCarry() {
    _carryingPhotos = true;
    notifyListeners();
  }

  /// The photos carried were dropped, or given up on.
  void endCarry() {
    if (!_carryingPhotos) return;
    _carryingPhotos = false;
    notifyListeners();
  }

  /// Turns selection mode on for plain selection, with nothing selected,
  /// unless it is on already.
  void _startSelecting() {
    if (_selectionMode) return;
    _selectionMode = true;
    _zoomLevel = PhotoZoomLevel.days;
    _addingToAlbum = null;
    _albumMemberIds = const {};
    _selectedIds.clear();
    _selectionAnchor = null;
  }

  /// Adds every selected Quark photo to [albumId], then leaves selection mode
  /// and, when anything was added, reloads the tree so the album's count
  /// follows (#3361). When adding to an album changed nothing, because every
  /// photo failed or could not go in, selection mode stays, so the user can
  /// try again.
  ///
  /// Device photos are counted as skipped, a photo the album already held as
  /// already in, and a photo the Quark refuses as failed, so the page can say
  /// what happened.
  Future<AddToAlbumOutcome> addSelectedToAlbum(int albumId) async {
    final outcome = await _addToAlbum(albumId, _selectedPhotos());
    if (outcome.added + outcome.alreadyIn > 0 || _addingToAlbum == null) {
      exitSelectionMode();
    }
    if (outcome.added > 0) await loadAlbums();
    return outcome;
  }

  /// Adds the photos [ids], carried out of the grid and dropped on [albumId]
  /// (#5876), and reloads the tree when any went in. When they were the
  /// selection it is done with, unless none of them could go in.
  Future<AddToAlbumOutcome> addCarriedToAlbum(
    int albumId,
    List<String> ids,
  ) async {
    final wereSelected = _selectionMode && ids.every(_selectedIds.contains);
    final outcome = await _addToAlbum(albumId, _photosById(ids.toSet()));
    if (wereSelected && outcome.added + outcome.alreadyIn > 0) {
      exitSelectionMode();
    }
    if (outcome.added > 0) await loadAlbums();
    return outcome;
  }

  /// Makes an album of the photos [ids], dropped on New album (#5876), under
  /// a name nothing else has, and leaves it as [namingAlbum] to be named.
  /// Takes the album away again when no photo could go in. Throws what the
  /// Quark threw when it could not make one.
  Future<({AlbumItem album, AddToAlbumOutcome outcome})> addCarriedToNewAlbum(
    List<String> ids,
  ) async {
    var name = 'New album';
    for (var n = 2; albumNameTaken(name); n++) {
      name = 'New album $n';
    }
    final album = (await _createAlbum(name)).toAlbumItem();
    final outcome = await addCarriedToAlbum(album.id, ids);
    if (outcome.added == 0) {
      await deleteAlbum(album.id);
    } else {
      _namingAlbumId = album.id;
      notifyListeners();
    }
    return (album: album, outcome: outcome);
  }

  /// The album a drop just made, waiting for its name, or null.
  AlbumItem? get namingAlbum => switch (_namingAlbumId) {
    final id? => albumById(id)?.toAlbumItem(),
    null => null,
  };

  /// Gives [namingAlbum] the name [name], or leaves it the one it has. Throws
  /// what the Quark threw.
  Future<void> nameNewAlbum(String name) async {
    final album = namingAlbum;
    _namingAlbumId = null;
    notifyListeners();
    if (album == null || name == album.name) return;
    await renameAlbum(album.id, name);
  }

  /// Takes back a drop on New album: [photos] come out, and the album goes
  /// too unless something else is in it by now.
  Future<void> undoNewAlbum(
    int albumId,
    List<({String serial, String relPath})> photos,
  ) async {
    if (_namingAlbumId == albumId) _namingAlbumId = null;
    await undoAddToAlbum(albumId, photos);
    if (albumById(albumId)?.itemCount == 0) await deleteAlbum(albumId);
  }

  /// Takes [photos], what one drop added, back out of [albumId]. Reloads the
  /// album too when it is showing by now. Throws the last thing the Quark
  /// threw, once it has tried them all.
  Future<void> undoAddToAlbum(
    int albumId,
    List<({String serial, String relPath})> photos,
  ) async {
    Object? error;
    for (final photo in photos) {
      try {
        await _removePhotoFromAlbum(
          albumId,
          deviceSerial: photo.serial,
          relPath: photo.relPath,
        );
      } catch (e) {
        error = e;
      }
    }
    _albumsCache.dropItems(albumId);
    await albumsChanged();
    if (error != null) throw error;
  }

  Future<AddToAlbumOutcome> _addToAlbum(
    int albumId,
    List<_Photo> photos,
  ) async {
    final added = <({String serial, String relPath})>[];
    var alreadyIn = 0;
    var skipped = 0;
    var failed = 0;
    Object? error;
    for (final photo in photos) {
      final relPath = photo.relPath;
      if (relPath == null) {
        skipped++;
        continue;
      }
      try {
        final isNew = await _addPhotoToAlbum(
          albumId,
          deviceSerial: photo.serial ?? '',
          relPath: relPath,
        );
        isNew
            ? added.add((serial: photo.serial ?? '', relPath: relPath))
            : alreadyIn++;
      } catch (e) {
        failed++;
        error = e;
      }
    }
    return AddToAlbumOutcome(
      added: added.length,
      addedPhotos: added,
      alreadyIn: alreadyIn,
      skipped: skipped,
      failed: failed,
      error: error,
    );
  }

  /// Reloads the album tree, and keeps it for the next visit. A failure
  /// leaves the last tree in place.
  ///
  /// A successful load also resolves an `?album=` value still pending, and
  /// loads that album's items. A failed one leaves the value pending for the
  /// next load, whether a manual refresh, a pull, or a resume.
  Future<void> loadAlbums() async {
    // Read before the request, so a tree from a Quark or account left
    // mid-request is not kept for the one that replaced it.
    final scope = _albumsCache.scope;
    var loaded = false;
    try {
      _albums = await _listAlbums(tree: true);
      loaded = true;
      _albumsFetched = true;
      if (scope == _albumsCache.scope) _albumsCache.putAlbums(_albums);
    } catch (e) {
      debugPrint('[photos_controller.dart] Error loading albums: $e');
    }
    _albumsLoading = false;
    final pending = _pendingLink;
    final showing = !loaded || pending == null
        ? null
        : showAlbum(link.resolveAlbumLink(_albums, pending)?.id);
    notifyListeners();
    await showing;
  }

  /// Reloads the tree and the showing album's items, after a change made
  /// outside the controller, such as the add-to-album sheet, so the
  /// sidebar's counts and the grid follow it (#3361).
  Future<void> albumsChanged() async {
    await Future.wait([loadAlbums(), _loadAlbumItems()]);
  }

  /// A fresh copy of the albums a photo can be added to, for a picker that
  /// loads its own. System albums are left out. Throws what the Quark threw.
  Future<List<AlbumItem>> fetchAlbums() async =>
      (await _listAlbums(tree: true)).toUserAlbumItems();

  /// The app album behind [id], searched through the whole tree.
  PhotoAlbum? albumById(int id) {
    PhotoAlbum? search(List<PhotoAlbum> albums) {
      for (final album in albums) {
        if (album.id == id) return album;
        final found = search(album.children);
        if (found != null) return found;
      }
      return null;
    }

    return search(_albums);
  }

  /// Whether an album other than [except] under [parentId] — null for the
  /// top level, where Favorites and Inbox sit too — is already named [name].
  ///
  /// Case is ignored for ASCII letters only, the way the Quark's database
  /// compares names. The tree can be stale, so the Quark's 409 stays the real
  /// guard; this only spares the user a round trip.
  bool albumNameTaken(String name, {int? parentId, int? except}) {
    final siblings = parentId == null
        ? _albums
        : albumById(parentId)?.children ?? const <PhotoAlbum>[];
    final wanted = _foldAscii(name.trim());
    return siblings.any(
      (album) => album.id != except && _foldAscii(album.name) == wanted,
    );
  }

  /// [text] with `A`-`Z` lowered and everything else as it was, like SQLite's
  /// case-insensitive collation.
  static String _foldAscii(String text) => String.fromCharCodes(
    text.codeUnits.map((c) => c >= 0x41 && c <= 0x5A ? c + 0x20 : c),
  );

  /// Shows the album [id] in the grid and loads its items, or goes back to
  /// All photos for null, in whichever category was showing. Items kept from
  /// the last time the album was open show until the load answers. Selection
  /// is a library feature, so showing an album ends it.
  Future<void> showAlbum(int? id) async {
    final wasRecent = _showsRecent;
    final listing = _listingFilter;
    _pendingLink = null;
    if (id != null) _smartAlbum = null;
    if (id == _albumId) return;
    _albumId = id;
    _albumItems = null;
    _albumError = null;
    final sort = _albumItemsOrder;
    final kept = id == null || !_filter.isEmpty
        ? null
        : _albumsCache.items(id, sort: sort.$1, order: sort.$2);
    if (kept != null) _showAlbumItems(kept, sort);
    if (id != null) {
      _selectionMode = false;
      _addingToAlbum = null;
      _albumMemberIds = const {};
      _selectedIds.clear();
    }
    if (_listingFilter != listing) return _relistLibrary();
    if (wasRecent != _showsRecent ||
        (id == null && _query.isNotEmpty && _matchedSearch == null)) {
      _restartSearch();
    }
    notifyListeners();
    await _loadAlbumItems();
  }

  /// Shows the album an `?album=` [value] names (see
  /// `resolveAlbumLink`), or All photos for null, empty, or a value naming no
  /// album. Before the tree has loaded, or while an earlier value still waits
  /// on a failed load, the value replaces the one waiting. So does a value
  /// the tree kept from the last visit cannot name: the album may be newer
  /// than that tree, so it waits for this visit's.
  Future<void> showAlbumLink(String? value) async {
    final wanted = value == null || value.isEmpty ? null : value;
    if (!_albumsLoading && _pendingLink == null) {
      final album = wanted == null
          ? null
          : link.resolveAlbumLink(_albums, wanted);
      if (wanted == null || album != null || _albumsFetched) {
        await showAlbum(album?.id);
        return;
      }
    }
    if (wanted == _pendingLink && _albumId == null) return;
    final listing = _listingFilter;
    if (wanted != null) _smartAlbum = null;
    _pendingLink = wanted;
    _albumId = null;
    _albumItems = null;
    _albumError = null;
    if (_listingFilter != listing) return _relistLibrary();
    notifyListeners();
  }

  /// Shows the smart album [smart] in place of the library or an album, or
  /// leaves it for whatever the URL names for null (#4180). Like opening an
  /// album, opening one ends a selection. It is not in the URL: the page
  /// moves the URL to the library, and that leaves it showing. The shared
  /// library is a filter on the library listing, so going into or out of it
  /// lists the library again (#4181).
  void showSmartAlbum(SmartAlbum? smart) {
    if (smart == _smartAlbum) return;
    final wasRecent = _showsRecent;
    final listing = _listingFilter;
    _smartAlbum = smart;
    if (smart != null) {
      _albumId = null;
      _pendingLink = null;
      _albumItems = null;
      _albumError = null;
      _selectionMode = false;
      _addingToAlbum = null;
      _albumMemberIds = const {};
      _selectedIds.clear();
    }
    if (_listingFilter != listing) {
      unawaited(_relistLibrary());
      return;
    }
    if (wasRecent != _showsRecent) _restartSearch();
    notifyListeners();
  }

  /// Shows the library narrowed to [type] of media (#4178), or leaves the
  /// view for the whole library for null. A view is a filter on the library
  /// listing, like a tag: it pages, sorts and searches the same way, and the
  /// Quark works out which photos belong from what it stored. Opening one
  /// leaves a smart album, and moves a phone off its device photos, which
  /// have no kinds on the Quark. The page moves the URL off an album first.
  Future<void> showMediaType(PhotoMediaType? type) async {
    if (type != null) {
      showSmartAlbum(null);
      if (_category == PhotoCategory.mobile) _category = PhotoCategory.quark;
    }
    if (type == _filter.kind) {
      notifyListeners();
      return;
    }
    await setFilter(filter.withKind(type));
  }

  /// Takes the photo [id] out of the showing album, then reloads the tree so
  /// the album's count follows. Throws what the Quark threw.
  Future<void> removeFromSelectedAlbum(String id) async {
    final albumId = selectedAlbumId;
    final photo = _byId(id);
    final relPath = photo?.relPath;
    if (albumId == null || relPath == null) return;
    await _removePhotoFromAlbum(
      albumId,
      deviceSerial: photo!.serial ?? '',
      relPath: relPath,
    );
    final items = _albumItems;
    if (albumId == _albumId && items != null) {
      _albumItems = [
        for (final item in items)
          if (item.id != id) item,
      ];
      notifyListeners();
    }
    await loadAlbums();
  }

  /// Where the Quark photo [id] is stored, or null for a device photo.
  ({String serial, String relPath})? quarkPathOf(String id) {
    final photo = _byId(id);
    final relPath = photo?.relPath;
    if (relPath == null) return null;
    return (serial: photo!.serial ?? '', relPath: relPath);
  }

  /// Downloads the Quark photo [id] to the device (#2276), losing what
  /// [strip] names, by default what Settings removes (#4496). Returns the
  /// photo's name and whether its location stayed because the Quark cannot
  /// remove it from that type; null for a device photo or a canceled save.
  /// Throws what the Quark threw.
  Future<({String name, bool locationKept})?> downloadPhoto(
    String id, {
    DownloadStrip? strip,
  }) async {
    final path = quarkPathOf(id);
    if (path == null) return null;
    final name = _byId(id)!.name;
    final saved = await _saveFile(
      path.relPath,
      serial: path.serial.isEmpty ? null : path.serial,
      fileName: name,
      strip: strip,
    );
    return saved == null
        ? null
        : (name: name, locationKept: saved.locationKept);
  }

  /// The displayable bytes of the Quark photo [id], through the photo cache,
  /// for copying it to the clipboard (#3436). Null for a device photo or one
  /// with nothing to show. Throws what the Quark threw.
  Future<Uint8List?> photoBytes(String id) async {
    final photo = _byId(id);
    if (photo?.relPath == null) return null;
    return _cachedBytes(photo!);
  }

  /// Copies the Quark photo [id] beside itself and reloads the library, so
  /// the copy shows. Returns the copy's file name, or null for a device
  /// photo. Throws what the Quark threw.
  Future<String?> copyPhoto(String id) async {
    final path = quarkPathOf(id);
    if (path == null) return null;
    final copy = await _copyPhoto(
      path.relPath,
      serial: path.serial.isEmpty ? null : path.serial,
    );
    _libraryTotalFilter = null;
    await refresh();
    return copy.split('/').last;
  }

  /// Moves the Quark photo [id] to the trash and reloads the library. Does
  /// nothing for a device photo. Throws what the Quark threw.
  Future<void> deletePhoto(String id) async {
    final path = quarkPathOf(id);
    if (path == null) return;
    final slash = path.relPath.lastIndexOf('/');
    await _deleteFile(
      slash < 0 ? '' : path.relPath.substring(0, slash),
      path.relPath.substring(slash + 1),
      deviceSerial: path.serial.isEmpty ? null : path.serial,
    );
    // Any album may have held it.
    _albumsCache.dropItems();
    _libraryTotalFilter = null;
    await refresh();
  }

  /// How many photos of a selection are worked on at once (#4154).
  static const int selectionConcurrency = 4;

  /// The most paths one trash request may carry, the Quark's
  /// `fileutil.MaxDeleteFiles`.
  static const int maxDeletePaths = 1000;

  /// Favorites every selected photo that is not one yet, or, when
  /// [selectionAllFavorites] (or [favorite] is false), takes them all out
  /// (#4154). A photo already in the wanted state is left alone, so a mixed
  /// selection is never toggled blindly. Reloads the album tree once at the
  /// end, so the Favorites count follows, and the grid when it lists
  /// favorites.
  Future<SelectionOutcome> favoriteSelected({bool? favorite}) {
    final want = favorite ?? !selectionAllFavorites;
    return _actOnSelection(
      (photos) => _eachOf(
        [
          for (final photo in photos)
            if (_isFavorite(photo.id) != want) photo,
        ],
        (photo) async {
          final serial = photo.serial ?? '';
          Future<bool> toggle() => _toggleFavorite(
            relPath: photo.relPath!,
            serial: serial.isNotEmpty ? serial : null,
          );
          // The star this page showed can be stale; a second toggle lands it
          // where the user asked.
          if (await toggle() != want && await toggle() != want) {
            throw StateError('favorite did not settle');
          }
          _setFavorite(photo.id, want);
        },
      ),
      reload: () async {
        for (final album in _albums) {
          if (album.isFavorites) _albumsCache.dropItems(album.id);
        }
        notifyListeners();
        await _reloadForFavorites();
      },
    );
  }

  /// Downloads the selected photos as one zip (#4195), or one zip per
  /// [FilesService.maxSelectionZipPaths] of them. A batch the Quark refuses
  /// fails as a whole and stays selected; a photo it cannot read is named in
  /// the zip's `skipped.txt` instead.
  Future<SelectionOutcome> downloadSelected() =>
      _actOnSelection((photos) async {
        const size = FilesService.maxSelectionZipPaths;
        final failed = <String>{};
        Object? error;
        for (var i = 0; i < photos.length; i += size) {
          final batch = photos.sublist(i, (i + size).clamp(0, photos.length));
          try {
            await _saveSelectionZip([
              for (final photo in batch)
                (serial: photo.serial ?? '', filePath: photo.relPath!),
            ]);
          } catch (e) {
            failed.addAll(batch.map((photo) => photo.id));
            error = e;
          }
        }
        return (failed: failed, error: error);
      });

  /// Copies every selected photo beside itself, [selectionConcurrency] at a
  /// time, then reloads the library once (#4154).
  Future<SelectionOutcome> copySelected() => _actOnSelection(
    (photos) => _eachOf(photos, (photo) async {
      await _copyPhoto(
        photo.relPath!,
        serial: (photo.serial ?? '').isEmpty ? null : photo.serial,
      );
    }),
    reload: () async {
      _libraryTotalFilter = null;
      await refresh();
    },
  );

  /// The account's photo edit presets, for Apply preset (#4205).
  Future<List<PhotoPreset>> loadPresets() => _listPresets();

  /// Queues one job that applies [preset] to every selected photo (skipping
  /// videos), over each with its original kept or [asCopies] (#4205). The
  /// Quark edits them in the background, so the selection ends once the job
  /// is queued and the grid updates as each photo's change arrives.
  Future<SelectionOutcome> applyPresetToSelected(
    PhotoPreset preset, {
    required bool asCopies,
  }) => _applyToSelected(
    preset.adjustments,
    asCopies: asCopies,
    presetName: preset.name,
  );

  /// Pastes [adjustments], the ones Copy edits copied in the editor, onto
  /// every selected photo (skipping videos) as one job, as Apply preset does
  /// (#4197). Each photo is saved over with its own original kept, so it
  /// reverts on its own, or [asCopies].
  Future<SelectionOutcome> pasteEditsToSelected(
    PhotoAdjustments adjustments, {
    required bool asCopies,
  }) => _applyToSelected(adjustments, asCopies: asCopies);

  /// Queues one job that applies [adjustments] to every selected photo,
  /// named after [presetName] when there is one.
  Future<SelectionOutcome> _applyToSelected(
    PhotoAdjustments adjustments, {
    required bool asCopies,
    String? presetName,
  }) => _actOnSelection((photos) async {
    try {
      await _applyAdjustments(
        adjustments,
        [
          for (final photo in photos)
            (serial: photo.serial ?? '', relPath: photo.relPath!),
        ],
        asCopies: asCopies,
        presetName: presetName,
      );
      return (failed: <String>{}, error: null);
    } catch (e) {
      return (failed: {for (final photo in photos) photo.id}, error: e);
    }
  }, only: (photo) => !photo.isVideo);

  /// Moves every selected photo to the trash in one request per storage
  /// device, then reloads the library once (#4154).
  Future<SelectionOutcome> deleteSelected() => _actOnSelection(
    (photos) async {
      final bySerial = <String, List<_Photo>>{};
      for (final photo in photos) {
        (bySerial[photo.serial ?? ''] ??= []).add(photo);
      }
      final failed = <String>{};
      Object? error;
      for (final MapEntry(key: serial, value: group) in bySerial.entries) {
        for (var i = 0; i < group.length; i += maxDeletePaths) {
          final batch = group.sublist(
            i,
            (i + maxDeletePaths).clamp(0, group.length),
          );
          try {
            await _deleteFiles([
              for (final photo in batch) photo.relPath!,
            ], deviceSerial: serial.isEmpty ? null : serial);
          } catch (e) {
            failed.addAll(batch.map((photo) => photo.id));
            error = e;
          }
        }
      }
      return (failed: failed, error: error);
    },
    reload: () async {
      // Any album may have held them.
      _albumsCache.dropItems();
      _libraryTotalFilter = null;
      await refresh();
    },
  );

  /// Archives the selection, or moves it into the private collection, for
  /// the signed-in account alone (#4487), [PhotoVisibilityService.maxPhotos]
  /// at a time. The photos leave the grid and the list kept for the next
  /// visit at once, then the library reloads. A private photo also leaves
  /// the album showing, and every copy this device kept of it is forgotten
  /// ([purgeCachedPhotos]); an archived one stays in its albums.
  Future<SelectionOutcome> markSelected(PhotoMark mark) {
    final moved = <_Photo>[];
    final private = mark == PhotoMark.private;
    return _actOnSelection(
      (photos) async {
        final failed = <String>{};
        Object? error;
        const size = PhotoVisibilityService.maxPhotos;
        for (var i = 0; i < photos.length; i += size) {
          final batch = photos.sublist(i, (i + size).clamp(0, photos.length));
          try {
            await _markPhotos(
              mark,
              marked: true,
              photos: [
                for (final photo in batch)
                  (serial: photo.serial ?? '', relPath: photo.relPath!),
              ],
            );
            moved.addAll(batch);
            if (private) {
              await _purgeCachedPhotos([
                for (final photo in batch)
                  (
                    serial: photo.serial ?? '',
                    relPath: photo.relPath!,
                    version: photo.thumbVersion,
                  ),
              ]);
            }
          } catch (e) {
            failed.addAll(batch.map((photo) => photo.id));
            error = e;
          }
        }
        return (failed: failed, error: error);
      },
      reload: () async {
        final gone = {for (final photo in moved) photo.id};
        _quark = [
          for (final photo in _quark)
            if (!gone.contains(photo.id)) photo,
        ];
        _quarkTotal = math.max(0, _quarkTotal - gone.length);
        _libraryTotal = math.max(0, _libraryTotal - gone.length);
        _libraryTotalFilter = null;
        if (_recent.isNotEmpty) {
          final kept = [
            for (final photo in _recent)
              if (!gone.contains(photo.id)) photo,
          ];
          _recentTotal = math.max(
            0,
            _recentTotal - (_recent.length - kept.length),
          );
          _recent = kept;
        }
        final search = _searchResults;
        if (search != null) {
          _searchResults = (
            query: search.query,
            recent: search.recent,
            photos: [
              for (final photo in search.photos)
                if (!gone.contains(photo.id)) photo,
            ],
            total: math.max(0, search.total - gone.length),
          );
        }
        final items = _albumItems;
        if (private && items != null) {
          _albumItems = [
            for (final item in items)
              if (!gone.contains(item.id)) item,
          ];
        }
        _listCache.dropPhotos([
          for (final photo in moved)
            (serial: photo.serial ?? '', relPath: photo.relPath!),
        ]);
        if (private) {
          _favoriteKeys.removeAll(gone);
          _albumsCache
            ..dropItems()
            ..dropAlbums();
        }
        notifyListeners();
        await refresh();
      },
    );
  }

  /// Moves the selected photos into the shared library when [add], or back
  /// into this account's own photos, then reloads the library (#4181).
  /// Photos already on that side are left alone. One the Quark skipped stays
  /// selected, and the outcome says why.
  Future<SelectionOutcome> moveSelectedToShared({required bool add}) =>
      _actOnSelection(
        (photos) => _moveToShared([
          for (final photo in photos)
            (serial: photo.serial ?? '', relPath: photo.relPath!),
        ], add: add),
        reload: _reloadMoved,
        only: (photo) => _isShared(photo) != add,
      );

  /// Moves one [photo] on the Quark into the shared library when [add], or
  /// back into this account's own photos, then reloads the library (#4181).
  /// Throws what the Quark threw, or why it left the photo where it was.
  Future<void> moveToShared(
    ({String serial, String relPath}) photo, {
    required bool add,
  }) async {
    final (:failed, :error) = await _moveToShared([photo], add: add);
    if (failed.isNotEmpty) throw error!;
    await _reloadMoved();
  }

  /// Moves [photos], [SharedLibraryService.maxPhotos] at a time, and drops
  /// the ones that moved from the list kept for the next visit: a moved photo
  /// has another path, so its old entry leads nowhere. Answers the ids of the
  /// ones that stayed, and why the last of them did.
  Future<({Set<String> failed, Object? error})> _moveToShared(
    List<({String serial, String relPath})> photos, {
    required bool add,
  }) async {
    final failed = <String>{};
    Object? error;
    const size = SharedLibraryService.maxPhotos;
    for (var i = 0; i < photos.length; i += size) {
      final batch = photos.sublist(i, math.min(i + size, photos.length));
      try {
        final result = await _moveShared(add: add, photos: batch);
        _listCache.dropPhotos(result.moved);
        for (final (:serial, :relPath, :reason) in result.skipped) {
          if (reason == 'already_there') continue;
          failed.add('$serial:$relPath');
          error = Errors.sharedLibrarySkip(reason);
        }
      } catch (e) {
        failed.addAll(batch.map((p) => '${p.serial}:${p.relPath}'));
        error = e;
      }
    }
    return (failed: failed, error: error);
  }

  /// Reloads after photos moved into or out of the shared library. Any album
  /// may hold one under its old path.
  Future<void> _reloadMoved() async {
    _albumsCache.dropItems();
    _libraryTotalFilter = null;
    await refresh();
  }

  /// Takes every selected photo out of the album showing,
  /// [selectionConcurrency] at a time, then reloads the tree once so the
  /// album's count follows (#4154). The files stay where they are.
  Future<SelectionOutcome> removeSelectedFromAlbum() async {
    final albumId = selectedAlbumId;
    if (albumId == null) return const SelectionOutcome();
    final removed = <String>{};
    return _actOnSelection(
      (photos) => _eachOf(photos, (photo) async {
        await _removePhotoFromAlbum(
          albumId,
          deviceSerial: photo.serial ?? '',
          relPath: photo.relPath!,
        );
        removed.add(photo.id);
      }),
      reload: () async {
        final items = _albumItems;
        if (albumId == _albumId && items != null) {
          _albumItems = [
            for (final item in items)
              if (!removed.contains(item.id)) item,
          ];
        }
        _albumsCache.dropItems(albumId);
        notifyListeners();
        await loadAlbums();
      },
    );
  }

  /// The selected photos, each with its device, for an action the Quark runs
  /// on them all at once, such as an export (#4209). Empty while the
  /// selection holds a photo only this phone has.
  List<({String serial, String relPath})> get selectedQuarkPhotos {
    final photos = _selectedPhotos();
    if (photos.any((photo) => photo.relPath == null)) return const [];
    return [
      for (final photo in photos)
        (serial: photo.serial ?? '', relPath: photo.relPath!),
    ];
  }

  /// [selectedQuarkPhotos] without the videos, for an action only a still
  /// photo takes, such as setting where it was taken (#4175).
  List<({String serial, String relPath})> get selectedQuarkStills {
    final photos = _selectedPhotos();
    if (photos.any((photo) => photo.relPath == null)) return const [];
    return [
      for (final photo in photos)
        if (!photo.isVideo)
          (serial: photo.serial ?? '', relPath: photo.relPath!),
    ];
  }

  /// Runs [act] on the selected photos, or those that pass [only], then
  /// [reload] once, and leaves only the photos that failed selected; selection
  /// ends when none did. A
  /// selection holding a device photo, or one already being acted on, runs
  /// nothing.
  Future<SelectionOutcome> _actOnSelection(
    Future<({Set<String> failed, Object? error})> Function(List<_Photo> photos)
    act, {
    Future<void> Function()? reload,
    bool Function(_Photo photo)? only,
  }) async {
    final selected = _selectedPhotos();
    if (_actingOnSelection ||
        selected.isEmpty ||
        selected.any((photo) => photo.relPath == null)) {
      return const SelectionOutcome();
    }
    final photos = only == null ? selected : selected.where(only).toList();
    if (photos.isEmpty) return const SelectionOutcome();
    _actingOnSelection = true;
    notifyListeners();
    try {
      final (:failed, :error) = await act(photos);
      if (failed.length < photos.length) await reload?.call();
      if (failed.isEmpty) {
        exitSelectionMode();
      } else {
        _selectedIds.retainAll(failed);
      }
      return SelectionOutcome(
        done: photos.length - failed.length,
        failed: failed.length,
        error: error,
      );
    } finally {
      _actingOnSelection = false;
      notifyListeners();
    }
  }

  /// Runs [each] on every one of [photos], [selectionConcurrency] at a time,
  /// and answers which photos failed and what the last failure threw.
  Future<({Set<String> failed, Object? error})> _eachOf(
    List<_Photo> photos,
    Future<void> Function(_Photo photo) each,
  ) async {
    final failed = <String>{};
    Object? error;
    final pool = TaskPool<_Photo>(
      concurrency: selectionConcurrency,
      worker: (photo) async {
        try {
          await each(photo);
        } catch (e) {
          failed.add(photo.id);
          error = e;
        }
      },
    );
    photos.forEach(pool.add);
    await pool.drain();
    return (failed: failed, error: error);
  }

  /// The selected photos on the Quark, for Save to phone (#4167). A photo
  /// only this phone has is left out: the phone has it already.
  List<SaveToPhoneItem> selectedSaveToPhoneItems() => [
    for (final photo in _selectedPhotos())
      if (photo.relPath case final relPath?)
        SaveToPhoneItem(
          serial: photo.serial ?? '',
          path: relPath,
          takenAt: photo.takenDate,
        ),
  ];

  /// The selected photos, each once, wherever the grid found them.
  List<_Photo> _selectedPhotos() => _photosById(_selectedIds);

  /// The photos with these [ids] among everything loaded.
  List<_Photo> _photosById(Set<String> ids) {
    if (ids.isEmpty) return const [];
    final found = <String, _Photo>{};
    for (final photo in [
      ..._quark,
      ..._mobile,
      ...?_albumItems,
      ...?_searchResults?.photos,
      ..._recent,
    ]) {
      if (ids.contains(photo.id)) {
        found.putIfAbsent(photo.id, () => photo);
      }
    }
    return found.values.toList(growable: false);
  }

  /// Whether the photo [id] is a favorite: starred, or in the Favorites
  /// album showing, which holds nothing else.
  bool _isFavorite(String id) =>
      _favoriteKeys.contains(id) || (selectedAlbum?.isFavorites ?? false);

  /// Records that the photo [id] is now a favorite or not, as [toggleFavorite]
  /// does, without telling listeners.
  void _setFavorite(String id, bool isFavorite) {
    _listCache.setFavorite(id, isFavorite: isFavorite);
    if (isFavorite) {
      _favoriteKeys.add(id);
      return;
    }
    _favoriteKeys.remove(id);
    // The Favorites album is the starred photos, so un-starring leaves it.
    final items = _albumItems;
    if (items != null && (selectedAlbum?.isFavorites ?? false)) {
      _albumItems = [
        for (final item in items)
          if (item.id != id) item,
      ];
    }
  }

  /// Loads the items of the album being shown, if any, and keeps them for
  /// the next time it is opened. A failure leaves items already showing in
  /// this sort in place; with none to show, it is kept for the page to word.
  Future<void> _loadAlbumItems() async {
    final id = _albumId;
    if (id == null) return;
    final request = ++_albumRequest;
    // Read before the request, so an answer for a Quark, account or sort
    // left mid-request is not kept for the one that replaced it.
    final scope = _albumsCache.scope;
    final sort = _albumItemsOrder;
    final query = _query;
    final filter = _filter.copyWith(q: query);
    try {
      final items = await _listAlbumItems(
        id,
        sort: sort.$1,
        order: sort.$2,
        filter: filter,
      );
      if (request != _albumRequest || isDisposed) return;
      _showAlbumItems(items, sort, query: query);
      // The cache is the whole album's, which a filtered listing is not.
      if (scope == _albumsCache.scope && filter.isEmpty) {
        _albumsCache.putItems(id, items, sort: sort.$1, order: sort.$2);
      }
    } catch (e) {
      if (request != _albumRequest || isDisposed) return;
      debugPrint('[photos_controller.dart] Error loading album items: $e');
      if (_albumItems == null || _albumItemsSort != sort) {
        _albumItems = null;
        _albumError = e;
      }
    }
    notifyListeners();
  }

  /// Puts [items], which arrived in [sort] and matching [query], in the
  /// grid as the showing album's.
  void _showAlbumItems(
    List<PhotoAlbumItem> items,
    (PhotoSortField, PhotoSortOrder) sort, {
    String query = '',
  }) {
    _albumItems = items.map(_Photo.fromAlbumItem).toList(growable: false);
    _albumItemIds = {
      for (final item in items) _Photo.fromAlbumItem(item).id: item.id,
    };
    _albumItemsQuery = query;
    _albumItemsSort = sort;
    _albumError = null;
  }

  /// Expands the album [id], or folds it.
  void toggleAlbumExpanded(int id) {
    if (!_expandedAlbumIds.remove(id)) _expandedAlbumIds.add(id);
    notifyListeners();
  }

  /// Opens the sidebar's whole Albums section, or folds it to its header.
  /// The selection, the sort and [expandedAlbumIds] are untouched.
  void toggleAlbumsSectionExpanded() {
    _albumsSectionExpanded = !_albumsSectionExpanded;
    notifyListeners();
  }

  /// Creates an album named [name], under [parentId] when given, and reloads
  /// the tree. Answers with the album, for a caller that has something to put
  /// in it already (#2041). Throws what the Quark threw.
  Future<AlbumItem> createAlbum(String name, {int? parentId}) async {
    final album = await _createAlbum(name, parentId: parentId);
    await loadAlbums();
    return album.toAlbumItem();
  }

  /// Makes a rule-based collection (#3570), from [preset] or named [name]
  /// with [rules], reloads the tree and answers its id. Throws what the
  /// Quark threw.
  Future<int> createCollection({
    String? preset,
    String name = '',
    CollectionRules? rules,
  }) async {
    final album = await _createCollection(
      preset: preset,
      name: name,
      rules: rules,
    );
    await loadAlbums();
    return album.id;
  }

  /// Replaces the rules of the collection [id], then reloads the tree and,
  /// when it shows, its photos. Throws what the Quark threw.
  Future<void> setCollectionRules(int id, CollectionRules rules) async {
    await _setCollectionRules(id, rules);
    await _afterCollectionChange(id);
  }

  /// Makes the collection [id] an ordinary album holding the photos it holds
  /// now. Throws what the Quark threw.
  Future<void> convertCollection(int id) async {
    await _convertCollection(id);
    await _afterCollectionChange(id);
  }

  /// The photos taken out of the collection [id] by hand.
  Future<List<CollectionExclusion>> collectionExclusions(int id) =>
      _listCollectionExclusions(id);

  /// Puts [photo] back in the collection [id]. Throws what the Quark threw.
  Future<void> restoreCollectionExclusion(
    int id,
    CollectionExclusion photo,
  ) async {
    await _restoreCollectionExclusion(id, photo);
    await _afterCollectionChange(id);
  }

  /// Gives the album [id] the auto-add rule [rule] (#3568), paused when
  /// [paused], and reloads what it filled. Throws what the Quark threw.
  Future<void> setAutoAdd(
    int id,
    AutoAddRule rule, {
    bool paused = false,
  }) async {
    await _setAutoAdd(id, rule, paused: paused);
    await _afterCollectionChange(id);
  }

  /// Removes the album [id]'s auto-add rule; the photos it added stay.
  /// Throws what the Quark threw.
  Future<void> removeAutoAdd(int id) async {
    await _removeAutoAdd(id);
    await _afterCollectionChange(id);
  }

  /// The photos the album [id]'s auto-add rule put in it, most recently
  /// added first: the rule's log.
  Future<List<PhotoAlbumItem>> autoAddLog(int id) async {
    final items = await _listAlbumItems(id);
    return [
      for (final item in items)
        if (item.autoAdded) item,
    ]..sort((a, b) => b.addedAt.compareTo(a.addedAt));
  }

  /// Reloads the tree and the showing album's photos, which the rules of
  /// the collection [id] may have changed.
  Future<void> _afterCollectionChange(int id) {
    _albumsCache.dropItems(id);
    return albumsChanged();
  }

  /// Renames the album [id] and reloads the tree. Throws what the Quark
  /// threw.
  Future<void> renameAlbum(int id, String name) async {
    await _renameAlbum(id, name);
    await loadAlbums();
  }

  /// Deletes the album [id] and reloads the tree. Throws what the Quark
  /// threw.
  Future<void> deleteAlbum(int id) async {
    await _deleteAlbum(id);
    await loadAlbums();
  }

  /// The serial of the device an upload goes to, as [resolveUploadSerial]
  /// works it out: `''` for built-in storage, null when [pick] was dismissed.
  /// [chooseDevice] asks even when there is a default storage device (#3194).
  /// Throws when the devices cannot be listed, which stops the upload (#3192).
  /// An account that is not an admin may write only its home, which is on
  /// built-in storage alone, so for an upload it gets `''` and is never asked
  /// (#5140). [forUpload] false picks a drive to read from, which any
  /// account may.
  Future<String?> uploadSerial({
    required Future<UploadTarget?> Function(
      List<UploadTarget> targets,
      UploadTarget initial,
      String? notice,
    )
    pick,
    bool chooseDevice = false,
    bool forUpload = true,
  }) async => forUpload && !_isAdmin()
      ? ''
      : resolveUploadSerial(
          pick: pick,
          chooseDevice: chooseDevice,
          listDevices: _listDevices,
        );

  /// Uploads [files] to the device with [serial], or the default device when
  /// null. Throws what the upload threw.
  ///
  /// With an [albumId], each uploaded photo is then added to that album
  /// (#2240), and the outcome says how many made it; null without one. A
  /// photo the Quark did not report a path for counts as failed.
  Future<AddToAlbumOutcome?> uploadPhotos(
    List<PlatformFile> files, {
    String? serial,
    int? albumId,
  }) async {
    _isUploading = true;
    notifyListeners();
    try {
      // Each photo's parts are built per attempt: a retry after the Quark
      // refused the batch partway resends only the photos that did not land
      // (#3533), and a part's body can be read only once.
      Future<List<http.MultipartFile>> Function() partsOf(PlatformFile file) =>
          () async {
            final path = file.path;
            final http.MultipartFile part;
            final Uint8List? thumbnail;
            final Uint8List? preview;
            if (!_isWeb && path != null && path.isNotEmpty) {
              part = await http.MultipartFile.fromPath(
                'files',
                path,
                filename: file.name,
              );
              thumbnail = await _renderQuietly(
                () => _renderFromPath(file.name, path),
              );
              preview = await _renderQuietly(
                () => _renderPreviewPath(file.name, path),
              );
            } else {
              final bytes = await file.readAsBytes();
              part = http.MultipartFile.fromBytes(
                'files',
                bytes,
                filename: file.name,
              );
              thumbnail = await _renderQuietly(
                () => _renderFromBytes(file.name, bytes),
              );
              preview = await _renderQuietly(
                () => _renderPreviewBytes(file.name, bytes),
              );
            }
            // The thumbnail and preview follow their file: the Quark pairs
            // them by name (#2379, #4470).
            return [
              part,
              if (thumbnail != null) thumbnailPart(file.name, thumbnail),
              if (preview != null) previewPart(file.name, preview),
            ];
          };
      final paths = await sendUploadBatch(
        files: [for (final file in files) partsOf(file)],
        send: (parts) => _uploadToLibrary(parts, serial: serial),
      );
      if (albumId == null) return null;
      var added = 0;
      Object? error;
      for (final relPath in paths) {
        try {
          await _addPhotoToAlbum(
            albumId,
            deviceSerial: serial ?? '',
            relPath: relPath,
          );
          added++;
        } catch (e) {
          error = e;
        }
      }
      return AddToAlbumOutcome(
        added: added,
        skipped: 0,
        failed: files.length - added,
        error: error,
      );
    } finally {
      _isUploading = false;
      notifyListeners();
    }
  }

  /// Sorts what was dropped onto the page into the photos, walking into
  /// dropped folders, and a count of the files that are not photos (#2214).
  ///
  /// By extension, the same table that decides which files open in the image
  /// viewer. A browser's MIME type for a raw camera file is often empty.
  ({List<PendingUpload> photos, int notPhotos}) sortDroppedFiles(
    List<DropItem> items,
  ) {
    final flattened = flattenDroppedItems(
      items,
      buildUpload: (file, name) async {
        final bytes = await _readDroppedFile(file);
        if (bytes == null || bytes.isEmpty) return null;
        return http.MultipartFile.fromBytes('files', bytes, filename: name);
      },
      renderThumbnail: _renderDroppedFile,
    );
    final photos = [
      for (final upload in flattened.uploads)
        if (fileKindForName(upload.name) == FileKind.image) upload,
    ];
    return (
      photos: photos,
      notPhotos: flattened.uploads.length - photos.length,
    );
  }

  /// Uploads the dropped [photos] to the device with [serial], or the
  /// default device when null, and returns how many went up. One request a
  /// photo, so only one is ever held in memory. Throws what the upload threw.
  Future<int> uploadDroppedPhotos(
    List<PendingUpload> photos, {
    String? serial,
  }) async {
    _isUploading = true;
    notifyListeners();
    try {
      var uploaded = 0;
      for (final photo in photos) {
        final file = await photo.build();
        if (file == null) continue;
        final render = photo.renderThumbnail;
        final thumbnail = render == null ? null : await _renderQuietly(render);
        try {
          await _uploadToLibrary([
            file,
            if (thumbnail != null) thumbnailPart(photo.name, thumbnail),
          ], serial: serial);
        } on UploadBatchFailure catch (e) {
          // The file landed and only a following part, its thumbnail, did
          // not (#3533). Sending it again would land a second copy.
          if (e.landed.isEmpty) rethrow;
        }
        uploaded++;
      }
      return uploaded;
    } finally {
      _isUploading = false;
      notifyListeners();
    }
  }

  /// Runs [render], treating a failure as nothing rendered: the photo still
  /// uploads without a client-rendered thumbnail.
  Future<Uint8List?> _renderQuietly(
    Future<Uint8List?> Function() render,
  ) async {
    try {
      return await render();
    } catch (e) {
      debugPrint('[photos_controller.dart] No thumbnail: $e');
      return null;
    }
  }

  /// Uploads [files] to the top of the drive, or an account's home when it is
  /// not an admin (#5140), and returns the files-relative path each one
  /// landed at (#2240). Whatever landed, in a batch that went
  /// through or one the Quark refused partway, goes into this device's backup
  /// record (#3569).
  Future<List<String>> _uploadToLibrary(
    List<http.MultipartFile> files, {
    String? serial,
  }) async {
    try {
      // Photos come off cameras with names like IMG_0001.jpg, so clashes are
      // routine and the file's name carries nothing the user chose. Rather
      // than the Quark's 409 (#2016), the import asks for both to be kept.
      final paths = await _uploadFiles(
        landingPath(isAdmin: _isAdmin(), username: _currentUsername()),
        files,
        serial: serial,
        keepBoth: true,
      );
      await _recordBackup(paths, serial: serial);
      return paths;
    } on UploadBatchFailure catch (e) {
      await _recordBackup(e.landed, serial: serial);
      rethrow;
    }
  }

  /// Where the thumbnail of the Quark photo [id] is served, or null for a
  /// device photo. A photo from the library listing gets its version in `v`,
  /// so the thumbnail is fetched once and then kept (#4217).
  Uri? thumbnailUrl(String id) {
    final photo = _byId(id);
    final relPath = photo?.relPath;
    if (relPath == null) return null;
    return withThumbnailVersion(
      _thumbnailUrl(relPath, serial: photo!.serial),
      photo.thumbVersion,
    );
  }

  /// Where the cover photo of the album [albumId] is served (#4194), or null
  /// for an album with no cover or none in the tree.
  Uri? albumCoverUrl(int albumId) => switch (albumById(albumId)?.cover) {
    (:final deviceSerial, :final relPath) => _thumbnailUrl(
      relPath,
      serial: deviceSerial,
    ),
    null => null,
  };

  /// The path and device of the Quark photo [id], or null for a device
  /// photo, for filling in a thumbnail the Quark lacks (#2381). A sample
  /// photo's thumbnail is a bundled asset and never asks.
  ({String path, String serial})? thumbnailSource(String id) {
    final photo = _byId(id);
    final relPath = photo?.relPath;
    if (relPath == null) return null;
    return (path: relPath, serial: photo!.serial ?? '');
  }

  /// The device asset behind [id], or null for a Quark photo.
  AssetEntity? assetFor(String id) => _byId(id)?.asset;

  /// Where the video at [index] of the grid streams from, and its name, or
  /// null when that item is a photo (#3428). A video is played from this
  /// URL, never downloaded whole.
  ({Uri url, String name})? videoAt(int index) {
    final photo = _tileAt(index);
    if (photo == null) return null;
    final relPath = photo.relPath;
    if (!photo.isVideo || relPath == null) return null;
    return (url: _mediaUrl(relPath, serial: photo.serial), name: photo.name);
  }

  /// Downloads the photo at [index] of the grid to open the viewer on, or
  /// null when there are no bytes to show. A video has none: it opens in the
  /// video player from [videoAt], so its bytes are never fetched (#3428).
  Future<LoadedPhoto?> openPhotoAt(int index) async {
    final photo = await _loadedTileAt(index);
    if (photo == null) return null;
    if (photo.isVideo) return null;
    final relPath = photo.relPath;
    final Uint8List? bytes;
    if (relPath == null) {
      bytes = await photo.asset!.originBytes;
    } else {
      bytes = await _downloadFileBytes(relPath, serial: photo.serial);
    }
    if (bytes == null) return null;
    return (bytes, photo.name, relPath, photo.serial);
  }

  /// Loads the photo at [index] for an open viewer, through the photo cache.
  ///
  /// Failures propagate unchanged so the viewer can offer a retry and the
  /// page can tell a 404 from a dropped request (#1708). A video loads no
  /// bytes: the viewer shows it from [videoAt] instead (#3428).
  Future<LoadedPhoto> loadPhotoAt(int index) async {
    final photo = await _loadedTileAt(index);
    if (photo == null) return (null, '', null, null);
    final relPath = photo.relPath;
    if (photo.isVideo) return (null, photo.name, relPath, photo.serial);
    if (relPath == null) {
      return (await photo.asset!.originBytes, photo.name, null, null);
    }
    return (await _cachedBytes(photo), photo.name, relPath, photo.serial);
  }

  /// Downloads the photo at [index] into the cache so the viewer's next step
  /// is instant (#1710). Device photos come off disk and are skipped, and so
  /// are videos, which stream rather than download (#3428). Returns the bytes,
  /// for the viewer to show while the photo is dragged in (#5723), or null for
  /// a photo it skipped.
  Future<Uint8List?> prefetchPhotoAt(int index) async {
    final photo = await _loadedTileAt(index);
    if (photo == null) return null;
    if (photo.relPath == null || photo.isVideo) return null;
    return _cachedBytes(photo);
  }

  /// The photo the grid's tile at [index] shows, its page fetched first when
  /// it has not loaded, so the viewer can step onto any photo of the library
  /// (#4494). Null past either end, and when the page would not load.
  Future<_Photo?> _loadedTileAt(int index) async {
    final photo = _tileAt(index);
    final slot = photo?.slot;
    if (slot == null) return photo;
    await _loadQuarkPage(slot ~/ pageSize);
    final loaded = _tileAt(index);
    return loaded == null || loaded.isPlaceholder ? null : loaded;
  }

  Future<Uint8List?> _cachedBytes(_Photo photo) => _bytesCache.fetch(
    PhotoBytesCache.key(photo.relPath!, photo.serial),
    () => _downloadFileBytes(photo.relPath!, serial: photo.serial),
  );
}

/// One refresh of Recently added (#4180), or the [error] that kept it away.
typedef _RecentPage = ({List<wire.PhotoItem> photos, int total, Object? error});

/// The Quark photos a listing returned, or the [error] that kept them away.
/// [runs] are the stretches of the library it holds, each from [offset] on;
/// a slot outside every run is left for its page to load (#4494). [months]
/// is the Quark's count of the library per month, null when it was not
/// asked or did not answer.
typedef _QuarkPage = ({
  List<({int offset, List<wire.PhotoItem> photos})> runs,
  List<({int year, int month, int count})>? months,
  int total,
  int pendingDates,
  bool folderFilter,
  Object? error,
});

/// One square of the grid: a photo, or a stack's [members] folded into the
/// one [photo] its tile shows, or, [expanded], one photo of an open stack
/// (#4184). [members] is empty for a photo in no stack.
/// [first] is where the tile's first photo sits in the grid's photos, stack
/// members and slots not loaded yet each counted, which is how the timeline
/// counts them (#4494).
typedef _Tile = ({
  _Photo photo,
  List<_Photo> members,
  bool expanded,
  int first,
});

/// One photo from either source, with what the services need to reach it.
class _Photo {
  const _Photo({
    required this.id,
    required this.name,
    this.relPath,
    this.serial,
    this.asset,
    this.hasLiveVideo = false,
    this.isVideo = false,
    this.duration,
    this.date,
    this.takenDate,
    this.thumbVersion,
    this.stackId,
    this.stackKind,
    this.slot,
    this.projection,
    this.inSharedLibrary = false,
    this.addedByGuest = false,
    this.guestName,
  });

  /// The library's slot [slot], whose page has not loaded yet (#4494).
  factory _Photo.placeholder(int slot) =>
      _Photo(id: '$_placeholderPrefix$slot', name: '', slot: slot);

  static const String _placeholderPrefix = 'placeholder#';

  /// Whether [id] names a [_Photo.placeholder]. No photo's id starts this
  /// way: a Quark photo's starts with its device serial and a colon, and a
  /// device photo's with `asset:`.
  static bool isPlaceholderId(String id) => id.startsWith(_placeholderPrefix);

  /// Where a placeholder sits in the library, or null for a photo.
  final int? slot;

  /// Whether this stands for a photo whose page has not loaded.
  bool get isPlaceholder => slot != null;

  /// A Quark-stored photo from the paginated photos endpoint.
  factory _Photo.fromWire(wire.PhotoItem photo) {
    final node = FileNode(
      name: photo.fileName,
      size: photo.size,
      isDir: false,
      deviceName: '',
      devicePath: '',
      deviceSerial: photo.serial,
      dirPath: photo.relPath,
    );
    return _Photo(
      id: '${node.deviceSerial}:${node.apiPath}',
      name: node.name,
      relPath: node.apiPath,
      serial: node.deviceSerial,
      hasLiveVideo: photo.hasLiveVideo,
      isVideo: photo.isVideo,
      duration: photo.duration,
      date: photo.mtime > 0
          ? DateTime.fromMillisecondsSinceEpoch(photo.mtime * 1000)
          : null,
      takenDate: photo.takenAt == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(photo.takenAt! * 1000),
      thumbVersion: thumbnailVersion(
        photo.mtime,
        photo.rotationQuarters,
        keyFrame: photo.keyFrameVersion,
        rawDevelop: photo.rawDevelopVersion,
      ),
      stackId: photo.stackId,
      stackKind: _stackKind(photo.stackKind),
      projection: photo.projection,
      inSharedLibrary: photo.inSharedLibrary,
    );
  }

  /// A Quark-stored photo in an album, keyed the way [_Photo.fromWire] keys
  /// the same photo in the library.
  /// An album item carries no media flag, so a video is known by its name.
  factory _Photo.fromAlbumItem(PhotoAlbumItem item) => _Photo(
    id: '${item.deviceSerial}:${item.relPath}',
    name: item.relPath.split('/').last,
    isVideo: fileKindForName(item.relPath) == FileKind.video,
    relPath: item.relPath,
    serial: item.deviceSerial,
    date: item.addedAt,
    takenDate: item.takenAt,
    stackId: item.stackId,
    stackKind: _stackKind(item.stackKind),
    addedByGuest: item.addedByGuest,
    guestName: item.guestName,
  );

  /// The package's kind for the Quark's `raw` or `burst`, null for anything
  /// else, which a newer Quark may send and this app does not fold.
  static PhotoStackKind? _stackKind(String? kind) => switch (kind) {
    'raw' => PhotoStackKind.raw,
    'burst' => PhotoStackKind.burst,
    _ => null,
  };

  /// A photo on this device.
  factory _Photo.fromAsset(AssetEntity asset) => _Photo(
    id: 'asset:${asset.id}',
    name: asset.id,
    asset: asset,
    // createDateTime reads a missing timestamp as 1970.
    date: asset.createDateSecond == null ? null : asset.createDateTime,
  );

  /// Unique across both sources, and stable across reloads.
  final String id;
  final String name;

  /// The Quark path, or null for a device photo.
  final String? relPath;
  final String? serial;

  /// The device asset, or null for a Quark photo.
  final AssetEntity? asset;
  final bool hasLiveVideo;

  /// Whether this is a video the library lists beside its photos (#3428),
  /// and its length when the Quark could read one.
  final bool isVideo;
  final Duration? duration;

  /// When the photo was added, as the date-added sort sees it: the file's
  /// modified time on the Quark, the time it joined an album, or a device
  /// photo's creation time. Null when the Quark sent none.
  final DateTime? date;

  /// When the photo was taken, from its EXIF data, as the date-taken sort
  /// sees it (#2592). Null when the Quark has not read one, in which case the
  /// sort and its month headers stand in [date], the way the Quark orders it.
  /// A device photo's creation time already is its capture time, so it
  /// carries none and uses [date].
  final DateTime? takenDate;

  /// The thumbnail's version, from the listing's mtime and rotation, which
  /// [PhotosController.thumbnailUrl] puts in `v` so the thumbnail is cached
  /// as immutable (#4217). Null for an album item, which carries neither,
  /// and for a device photo.
  final String? thumbVersion;

  /// The RAW+JPEG pair or burst this photo belongs to, and its kind, or
  /// null for none (#4184).
  final String? stackId;
  final PhotoStackKind? stackKind;

  /// Whether this is a panorama or a 360 photo, null for a flat one and for
  /// one the Quark has not read (#4505).
  final PanoramaKind? projection;

  /// Whether the listing put this in the household's shared library (#4181).
  /// False for an album item, which does not say; ask [PhotosController]'s
  /// `_isShared`.
  final bool inSharedLibrary;

  /// Whether the photo was added through a write-only guest upload link (#4183).
  final bool addedByGuest;

  /// Optional display name typed by the guest who uploaded this photo (#4183).
  final String? guestName;

  bool get isRemote => relPath != null;

  /// What a search matches: the file name, which for a device photo is its
  /// title, [name] being only its asset id.
  String get searchName => asset?.title ?? name;
}
