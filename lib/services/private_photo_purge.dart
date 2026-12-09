import 'package:flutter/painting.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/kept_albums_controller.dart';
import 'package:quark/controllers/photo_bytes_cache.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/services/kept_albums_store.dart';
import 'package:quark/services/photo_disk_cache.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';

/// A photo whose cached copies are to go: its drive serial (`''` for the
/// internal drive), its path, and the thumbnail version the grid named in
/// `v`, when it knew one.
typedef PurgedPhoto = ({String serial, String relPath, String? version});

/// Forgets every copy this device holds of [photos] (#4487): their
/// thumbnails, on disk and decoded, in every size and cached version; their
/// bytes in [PhotoBytesCache], original and preview; both renditions in
/// [PhotoDiskCache], kept albums' included; the photos and favorite keys in
/// [PhotosListCache]; the album tree and items in [AlbumsCache]; and offline
/// kept album listings in [KeptAlbumsStore]. Flutter's decoded image cache is
/// emptied too, since the viewer's bytes are cached there under no path.
///
/// Run when a photo is made private, so nothing on this device shows it
/// after the mark, and when the private collection locks, for the photos it
/// showed while open. On the web the browser keeps its own cache, which the
/// Quark answers `no-cache` for a private thumbnail.
Future<void> purgeCachedPhotos(Iterable<PurgedPhoto> photos) async {
  final list = photos.toList(growable: false);
  if (list.isEmpty) return;
  final paths = [
    for (final photo in list) (serial: photo.serial, relPath: photo.relPath),
  ];
  for (final photo in list) {
    final serial = photo.serial.isEmpty ? null : photo.serial;
    await ThumbnailCacheManager.evictPath(
      photo.relPath,
      serial: serial,
      version: photo.version,
    );
    PhotoBytesCache.instance
      ..evict(PhotoBytesCache.key(photo.relPath, serial))
      ..evict(PhotoBytesCache.previewKey(photo.relPath, serial));
    await PhotoDiskCache.evict(photo.relPath, serial: serial);
  }
  PhotosListCache.instance.dropPhotos(paths);
  AlbumsCache.instance
    ..dropItems()
    ..dropAlbums();
  KeptAlbumsController.instance.dropPhotos(paths);
  await KeptAlbumsStore.dropPhotos(paths);
  PaintingBinding.instance.imageCache
    ..clear()
    ..clearLiveImages();
}
