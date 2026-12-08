import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/photo_bytes_cache.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/models/kept_album.dart';
import 'package:quark/models/paginated_photos_response.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/kept_albums_store.dart';
import 'package:quark/services/photo_disk_cache.dart';
import 'package:quark/services/photo_disk_store.dart';
import 'package:quark/services/private_photo_purge.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/photo_disk_stores.dart';
import '../support/secure_storage.dart';

class _PendingImage extends ImageStreamCompleter {}

/// #4487: purging a private photo clears every copy and metadata entry on
/// this device — thumbnails across every size and version, viewer bytes,
/// budgeted and kept disk stores, the cached library page and favorites,
/// album tree and items, and offline kept album listings.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final stored = <String, String>{};
  final settings = AppSettings.instance;
  final bytes = Uint8List.fromList([0xff, 0xd8, 1, 2, 3]);

  late Directory tempDir;
  late CacheManager thumbManager;
  late List<PhotoDiskStore> openDiskStores;
  late Future<PhotoDiskStore?> prevPreviews;
  late Future<PhotoDiskStore?> prevOriginals;
  late Future<PhotoDiskStore?> prevKeptPreviews;
  late Future<PhotoDiskStore?> prevKeptOriginals;

  setUpAll(() => mockSecureStorage(stored));

  setUp(() async {
    stored.clear();
    SharedPreferences.setMockInitialValues({});
    await settings.load();
    await settings.addHost(
      HostEntry(name: 'Home', hostAddress: 'https://quark.local'),
    );
    await settings.setUsername('ada');
    await settings.setSessionToken('token-a');

    tempDir = await Directory.systemTemp.createTemp('private_photo_purge');
    thumbManager = CacheManager(
      Config(
        'testThumbnails',
        repo: JsonCacheInfoRepository.withFile(
          File('${tempDir.path}/thumbs.json'),
        ),
        fileSystem: MemoryCacheSystem(),
      ),
    );
    ThumbnailCacheManager.instance = thumbManager;

    prevPreviews = PhotoDiskCache.previews;
    prevOriginals = PhotoDiskCache.originals;
    prevKeptPreviews = PhotoDiskCache.keptPreviews;
    prevKeptOriginals = PhotoDiskCache.keptOriginals;
    final previews = memoryPhotoDiskStore(
      tempDir,
      MemoryCacheSystem(),
      storeKey: 'previews',
    );
    final originals = memoryPhotoDiskStore(
      tempDir,
      MemoryCacheSystem(),
      storeKey: 'originals',
    );
    final keptPreviews = memoryPhotoDiskStore(
      tempDir,
      MemoryCacheSystem(),
      storeKey: 'keptPreviews',
    );
    final keptOriginals = memoryPhotoDiskStore(
      tempDir,
      MemoryCacheSystem(),
      storeKey: 'keptOriginals',
    );
    openDiskStores = [previews, originals, keptPreviews, keptOriginals];
    PhotoDiskCache.previews = Future.value(previews);
    PhotoDiskCache.originals = Future.value(originals);
    PhotoDiskCache.keptPreviews = Future.value(keptPreviews);
    PhotoDiskCache.keptOriginals = Future.value(keptOriginals);

    PhotoBytesCache.instance.clear();
    PhotosListCache.instance.clear();
    AlbumsCache.instance.clear();
    KeptAlbumsStore.loaded = const [];
    PaintingBinding.instance.imageCache.clear();
  });

  tearDown(() async {
    await thumbManager.dispose();
    PhotoDiskCache.previews = prevPreviews;
    PhotoDiskCache.originals = prevOriginals;
    PhotoDiskCache.keptPreviews = prevKeptPreviews;
    PhotoDiskCache.keptOriginals = prevKeptOriginals;
    for (final store in openDiskStores) {
      await store.close();
    }
    PhotoBytesCache.instance.clear();
    PhotosListCache.instance.clear();
    AlbumsCache.instance.clear();
    KeptAlbumsStore.loaded = const [];
    PaintingBinding.instance.imageCache.clear();
    await tempDir.delete(recursive: true);
  });

  test(
    'clears thumbnails across every cached version even when version is null',
    () async {
      final unversioned = FilesService.constructThumbnailUrl(
        'camera/secret.jpg',
        serial: 'sd1',
        size: 'sm',
      );
      final v1 = FilesService.constructThumbnailUrl(
        'camera/secret.jpg',
        serial: 'sd1',
        size: 'sm',
        version: '1700000000.0',
      );
      final v2 = FilesService.constructThumbnailUrl(
        'camera/secret.jpg',
        serial: 'sd1',
        size: 'lg',
        version: '1700000001.1',
      );
      final otherPhoto = FilesService.constructThumbnailUrl(
        'camera/public.jpg',
        serial: 'sd1',
        size: 'sm',
        version: '1700000000.0',
      );
      final otherSerial = FilesService.constructThumbnailUrl(
        'camera/secret.jpg',
        size: 'sm',
        version: '1700000000.0',
      );

      for (final uri in [unversioned, v1, v2, otherPhoto, otherSerial]) {
        await thumbManager.putFile(
          uri.toString(),
          bytes,
          key: ThumbnailCacheManager.keyFor(uri),
        );
      }

      await purgeCachedPhotos([
        (serial: 'sd1', relPath: 'camera/secret.jpg', version: null),
      ]);

      expect(
        await thumbManager.getFileFromCache(
          ThumbnailCacheManager.keyFor(unversioned),
        ),
        isNull,
      );
      expect(
        await thumbManager.getFileFromCache(ThumbnailCacheManager.keyFor(v1)),
        isNull,
      );
      expect(
        await thumbManager.getFileFromCache(ThumbnailCacheManager.keyFor(v2)),
        isNull,
      );
      expect(
        await thumbManager.getFileFromCache(
          ThumbnailCacheManager.keyFor(otherPhoto),
        ),
        isNotNull,
      );
      expect(
        await thumbManager.getFileFromCache(
          ThumbnailCacheManager.keyFor(otherSerial),
        ),
        isNotNull,
      );
    },
  );

  test('clears bytes, disk stores, list cache and favorites, albums cache, '
      'kept albums store, and decoded image cache', () async {
    // PhotoBytesCache (original + preview)
    PhotoBytesCache.instance
      ..put(PhotoBytesCache.key('camera/secret.jpg', 'sd1'), bytes)
      ..put(PhotoBytesCache.previewKey('camera/secret.jpg', 'sd1'), bytes)
      ..put(PhotoBytesCache.key('camera/keep.jpg', 'sd1'), bytes);

    // PhotoDiskCache (budgeted + kept, both renditions)
    await PhotoDiskCache.original(
      'camera/secret.jpg',
      serial: 'sd1',
      download: () async => bytes,
    );
    await PhotoDiskCache.preview(
      'camera/secret.jpg',
      serial: 'sd1',
      download: () async => bytes,
    );
    await PhotoDiskCache.keep(
      'camera/secret.jpg',
      serial: 'sd1',
      rendition: KeptRendition.original,
      download: () async => bytes,
    );
    await PhotoDiskCache.keep(
      'camera/secret.jpg',
      serial: 'sd1',
      rendition: KeptRendition.preview,
      download: () async => bytes,
    );
    await PhotoDiskCache.original(
      'camera/keep.jpg',
      serial: 'sd1',
      download: () async => bytes,
    );

    // PhotosListCache (page + favorites)
    PhotosListCache.instance
      ..putPhotos(
        const [
          PhotoItem(
            relPath: 'camera/secret.jpg',
            fileName: 'secret.jpg',
            size: 1,
            mtime: 0,
            serial: 'sd1',
          ),
          PhotoItem(
            relPath: 'camera/keep.jpg',
            fileName: 'keep.jpg',
            size: 1,
            mtime: 0,
            serial: 'sd1',
          ),
        ],
        total: 2,
        sort: PhotoSortField.added,
        order: PhotoSortOrder.desc,
      )
      ..putFavoriteKeys({'sd1:camera/secret.jpg', 'sd1:camera/keep.jpg'});

    // AlbumsCache (album tree + items)
    final now = DateTime.utc(2026);
    AlbumsCache.instance
      ..putAlbums([
        PhotoAlbum(
          id: 7,
          name: 'Trip',
          createdAt: now,
          updatedAt: now,
          itemCount: 2,
        ),
      ])
      ..putItems(
        7,
        [
          PhotoAlbumItem(
            id: 1,
            albumId: 7,
            deviceSerial: 'sd1',
            relPath: 'camera/secret.jpg',
            addedAt: now,
          ),
        ],
        sort: PhotoSortField.added,
        order: PhotoSortOrder.desc,
      );

    // KeptAlbumsStore (active account + another account)
    final secretItem = PhotoAlbumItem(
      id: 1,
      albumId: 7,
      deviceSerial: 'sd1',
      relPath: 'camera/secret.jpg',
      addedAt: now,
    );
    final keepItem = PhotoAlbumItem(
      id: 2,
      albumId: 7,
      deviceSerial: 'sd1',
      relPath: 'camera/keep.jpg',
      addedAt: now,
    );
    await KeptAlbumsStore.save([
      KeptAlbum(
        albumId: 7,
        name: 'Trip',
        host: settings.activeHost!,
        account: 'ada',
        items: [secretItem, keepItem],
      ),
      KeptAlbum(
        albumId: 8,
        name: 'Hers',
        host: settings.activeHost!,
        account: 'grace',
        items: [secretItem],
      ),
    ]);

    // Decoded image cache
    PaintingBinding.instance.imageCache.putIfAbsent(
      'decoded-secret',
      _PendingImage.new,
    );

    await purgeCachedPhotos([
      (serial: 'sd1', relPath: 'camera/secret.jpg', version: '1700000000.0'),
    ]);

    // PhotoBytesCache
    expect(
      PhotoBytesCache.instance.get(
        PhotoBytesCache.key('camera/secret.jpg', 'sd1'),
      ),
      isNull,
    );
    expect(
      PhotoBytesCache.instance.get(
        PhotoBytesCache.previewKey('camera/secret.jpg', 'sd1'),
      ),
      isNull,
    );
    expect(
      PhotoBytesCache.instance.get(
        PhotoBytesCache.key('camera/keep.jpg', 'sd1'),
      ),
      isNotNull,
    );

    // PhotoDiskCache
    final secretKey = PhotoDiskCache.keyFor('camera/secret.jpg', serial: 'sd1');
    for (final store in openDiskStores) {
      expect(await store.read(secretKey), isNull);
    }
    expect(
      await (await PhotoDiskCache.originals)!.read(
        PhotoDiskCache.keyFor('camera/keep.jpg', serial: 'sd1'),
      ),
      isNotNull,
    );

    // PhotosListCache page + favorites
    final cachedPage = PhotosListCache.instance.photos(
      sort: PhotoSortField.added,
      order: PhotoSortOrder.desc,
    )!;
    expect(cachedPage.photos.map((p) => p.fileName), ['keep.jpg']);
    expect(cachedPage.total, 1);
    expect(PhotosListCache.instance.favoriteKeys, {'sd1:camera/keep.jpg'});

    // AlbumsCache items + albums tree
    expect(
      AlbumsCache.instance.items(
        7,
        sort: PhotoSortField.added,
        order: PhotoSortOrder.desc,
      ),
      isNull,
    );
    expect(AlbumsCache.instance.albums, isNull);

    // KeptAlbumsStore (memory + reloaded from SharedPreferences)
    final adaAlbum = KeptAlbumsStore.find(
      7,
      host: settings.activeHost,
      account: 'ada',
    )!;
    expect(adaAlbum.items.map((item) => item.relPath), ['camera/keep.jpg']);
    final graceAlbum = KeptAlbumsStore.find(
      8,
      host: settings.activeHost,
      account: 'grace',
    )!;
    expect(graceAlbum.items.map((item) => item.relPath), ['camera/secret.jpg']);

    final persisted = await KeptAlbumsStore.load();
    final persistedAda = persisted.firstWhere((a) => a.albumId == 7);
    expect(persistedAda.items.map((item) => item.relPath), ['camera/keep.jpg']);

    // Decoded image cache
    expect(
      PaintingBinding.instance.imageCache.containsKey('decoded-secret'),
      isFalse,
    );
  });
}
