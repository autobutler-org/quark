import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/demo_library.dart';
import 'package:quark/services/demo_quark.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/cache_manager_image.dart';
import 'package:quark/utils/decode_once_image.dart';
import 'package:quark/utils/thumbnail_cache_config.dart';
import 'package:quark/utils/thumbnail_cache_key.dart';

/// The disk cache every Quark thumbnail goes through (#1777): one store for
/// the whole app, sized by [ThumbnailCacheConfig], and the key each thumbnail
/// is filed under.
///
/// A widget shows [image]. On the web caching is left to the browser and the
/// store goes unused.
///
/// A thumbnail whose URL names its version in `v` comes back from the Quark as
/// immutable, so the store keeps it for a year without revalidating; any other
/// is revalidated by ETag each time it is shown (#4217).
abstract final class ThumbnailCacheManager {
  /// The one store, shared so its object budget is counted once. A test
  /// swaps in a fake one so thumbnails load without the network or a disk.
  static BaseCacheManager instance = CacheManager(
    Config(
      ThumbnailCacheConfig.storeKey,
      stalePeriod: ThumbnailCacheConfig.stalePeriod,
      maxNrOfCacheObjects: ThumbnailCacheConfig.maxObjects,
    ),
  );

  /// The cache key for the thumbnail at [url], as built by
  /// `FilesService.constructThumbnailUrl`: the active Quark, the account
  /// signed in on it, and the file, but never the session token in [url].
  static String keyFor(Uri url) => thumbnailCacheKey(
    url,
    host: AppSettings.instance.activeHost,
    account: AppSettings.instance.username,
  );

  /// The thumbnail at [url] as a photo grid tile shows it: from [instance],
  /// decoded at [ThumbnailCacheConfig.memCacheWidth], and decoded once
  /// however often its tile is scrolled away and back (#3366).
  static ImageProvider image(Uri url) => DecodeOnceImage(
    ResizeImage(fullImage(url), width: ThumbnailCacheConfig.memCacheWidth),
  );

  /// The thumbnail at [url] at its own size, for a picture that fills the
  /// screen rather than a grid tile: a Live Photo's key photo in the viewer
  /// (#4159). Two calls with one URL give equal providers, so a rebuild
  /// keeps the picture it has.
  ///
  /// The demo Quark's come straight from the app's assets, on the web too,
  /// where the browser would otherwise fetch them (#5668).
  static ImageProvider fullImage(Uri url) => url.host == _demoHost
      ? AssetImage(_demoAsset(url))
      : CacheManagerImage(
          url.toString(),
          cacheKey: keyFor(url),
          cacheManager: instance,
        );

  static final String _demoHost = Uri.parse(demoHostAddress).host;

  /// The sample picture behind a thumbnail [url] of the demo Quark's.
  ///
  /// api: none
  static String _demoAsset(Uri url) {
    final path = url.pathSegments.skip(apiBasePathSegments.length + 1);
    return DemoLibrary.assetFor(path.join('/')) ?? 'missing';
  }

  /// Forgets the thumbnail at [url], on disk in [manager] ([instance] when
  /// null) and decoded in memory, so its next load fetches it again.
  ///
  /// Every decoded copy goes: the full-size one, the width-bounded one a
  /// photo grid tile holds, and the [image] around it.
  static Future<void> evict(Uri url, {BaseCacheManager? manager}) async {
    final target = manager ?? instance;
    final key = keyFor(url);
    try {
      await target.removeFile(key);
    } on Exception {
      // Best effort: unversioned bytes left behind are shown once more and
      // then replaced, since every load revalidates them by ETag. A versioned
      // entry is never asked for again once its version has moved on.
    }
    await _evictDecoded(url.toString(), key, target);
  }

  /// Forgets every cached thumbnail for [filePath] on drive [serial], in every
  /// size and version, on disk in [manager] ([instance] when null) and decoded
  /// in memory.
  ///
  /// When [manager] is a [CacheManager], its repository is scanned so any
  /// cached version `v` — including older ones or ones the caller did not
  /// know — is evicted too.
  static Future<void> evictPath(
    String filePath, {
    String? serial,
    String? version,
    BaseCacheManager? manager,
  }) async {
    final target = manager ?? instance;
    final cleanSerial = serial?.trim() ?? '';
    final nullableSerial = cleanSerial.isEmpty ? null : cleanSerial;
    final urlPath = FilesService.constructThumbnailUrl(
      filePath,
      serial: nullableSerial,
    ).path;
    final host = AppSettings.instance.activeHost ?? '';
    final account = AppSettings.instance.username ?? '';

    final evictedKeys = <String>{};
    if (target is CacheManager) {
      try {
        await target.config.repo.open();
        final objects = await target.config.repo.getAllObjects();
        for (final obj in objects) {
          if (!thumbnailCacheKeyMatches(
            obj.key,
            urlPath: urlPath,
            serial: cleanSerial,
            host: host,
            account: account,
          )) {
            continue;
          }
          evictedKeys.add(obj.key);
          try {
            await target.removeFile(obj.key);
          } on Exception {
            // Best effort.
          }
          await _evictDecoded(obj.url, obj.key, target);
        }
      } on Exception {
        // Best effort: fall through to direct eviction below.
      }
    }

    for (final size in const [null, 'sm', 'lg']) {
      for (final v in {null, version}) {
        final url = FilesService.constructThumbnailUrl(
          filePath,
          serial: nullableSerial,
          size: size,
          version: v,
        );
        if (evictedKeys.contains(keyFor(url))) continue;
        await evict(url, manager: target);
      }
    }
  }

  static Future<void> _evictDecoded(
    String url,
    String key,
    BaseCacheManager manager,
  ) async {
    final image = CacheManagerImage(url, cacheKey: key, cacheManager: manager);
    await image.evict();
    final resized = ResizeImage(
      image,
      width: ThumbnailCacheConfig.memCacheWidth,
    );
    await resized.evict();
    await DecodeOnceImage(resized).evict();
  }
}
