import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark/models/paginated_photos_response.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/listing_snapshot_config.dart';
import 'package:quark/utils/listing_snapshot_store.dart';
import 'package:quark/utils/photo_grid_config.dart';

/// The Quark photos a visit to the Photos page left behind, how many the
/// Quark holds in all, and how many of those it had still to date (#3356).
typedef CachedPhotoPage = ({
  List<PhotoItem> photos,
  int total,
  int pendingDates,
});

/// The first page of Quark photos and the favorite keys from the last visit
/// to the Photos page, so the next one has a grid on its first frame while a
/// refresh runs (#1778).
///
/// Sibling to `FileTypeListingCache`, which does this for Docs and Sheets.
/// Everything belongs to the active Quark and account: once either changes,
/// what was kept is forgotten, so one Quark's photos never show for another.
/// Photos are kept with the sort they arrived in and shown only under that
/// sort, and no more than [PhotoGridConfig.maxCachedPhotos] are kept. Device
/// photos come off disk and are not kept at all.
///
/// [instance] also writes what it keeps to disk after every change, and
/// [hydrate] reads it back on the next launch, so a cold launch has a grid
/// before the first listing answers (#1781). The snapshot belongs to
/// [snapshotScope], and holds only what the listings returned: no photo
/// bytes and no thumbnails. No more than
/// [ListingSnapshotConfig.maxFavoriteKeys] favorites are written.
///
/// ```dart
/// final cached = PhotosListCache.instance.photos(sort: sort, order: order);
/// PhotosListCache.instance.putPhotos(
///   page.photos,
///   total: page.total,
///   sort: sort,
///   order: order,
/// );
/// ```
class PhotosListCache {
  /// [scope] defaults to the active Quark and account; a test passes its own.
  /// With a [store], what is kept is also written there for [diskScope],
  /// which defaults to [snapshotScope]; without one, it stays in memory.
  PhotosListCache({
    String Function()? scope,
    ListingSnapshotStore? store,
    String? Function()? diskScope,
  }) : _scope = scope ?? (() => quarkAccountScope),
       _store = store,
       _diskScope = diskScope ?? (() => snapshotScope);

  /// The cache every Photos page shares, and the only one kept on disk.
  static final instance = PhotosListCache(store: listingSnapshotStore);

  /// The name the snapshot is stored under.
  static const _snapshotName = 'photos';

  final String Function() _scope;
  final ListingSnapshotStore? _store;
  final String? Function() _diskScope;

  /// The read [hydrate] started, if any.
  Future<void>? _hydration;

  /// Bumped by every change, so a snapshot read across one does not put
  /// back what it changed.
  int _generation = 0;

  /// The [scope] everything below was kept for.
  String? _keptFor;
  (PhotoSortField, PhotoSortOrder)? _sort;
  CachedPhotoPage? _page;
  Set<String>? _favoriteKeys;

  /// The Quark and account in use right now. An answer asked for under one
  /// scope must not be kept once this has moved on.
  String get scope => _scope();

  /// Forgets what another Quark or account left.
  void _enterScope() {
    final current = scope;
    if (current == _keptFor) return;
    clear();
    _keptFor = current;
  }

  /// The photos last kept in this [sort] and [order], or null when there are
  /// none.
  CachedPhotoPage? photos({
    required PhotoSortField sort,
    required PhotoSortOrder order,
  }) {
    _enterScope();
    return _sort == (sort, order) ? _page : null;
  }

  /// Keeps the head of [photos], which arrived in [sort] and [order], the
  /// Quark's [total] and its [pendingDates], in place of what was kept before.
  void putPhotos(
    List<PhotoItem> photos, {
    required int total,
    required PhotoSortField sort,
    required PhotoSortOrder order,
    int pendingDates = 0,
  }) {
    _enterScope();
    _sort = (sort, order);
    _page = (
      photos: List.unmodifiable(photos.take(PhotoGridConfig.maxCachedPhotos)),
      total: total,
      pendingDates: pendingDates,
    );
    _changed();
  }

  /// Forgets the photos at [paths], each a drive serial (`''` for the
  /// internal drive) and a path, wherever they sit in the kept page or the
  /// kept favorite keys, and counts them out of its total. An archived or
  /// private photo has left the library (#4487), so the next visit must not
  /// draw it on its first frame while the refresh runs.
  void dropPhotos(Iterable<({String serial, String relPath})> paths) {
    _enterScope();
    String key(String serial, String relPath) =>
        '$serial:${relPath.replaceAll(RegExp(r'^/+|/+$'), '')}';
    final gone = {for (final path in paths) key(path.serial, path.relPath)};
    if (gone.isEmpty) return;
    _favoriteKeys?.removeWhere((fav) {
      final sep = fav.indexOf(':');
      if (sep < 0) return false;
      return gone.contains(key(fav.substring(0, sep), fav.substring(sep + 1)));
    });
    final page = _page;
    if (page != null) {
      final kept = [
        for (final photo in page.photos)
          if (!gone.contains(key(photo.serial, photo.relPath))) photo,
      ];
      if (kept.length != page.photos.length) {
        _page = (
          photos: List.unmodifiable(kept),
          total: math.max(0, page.total - (page.photos.length - kept.length)),
          pendingDates: page.pendingDates,
        );
      }
    }
    // Written even when nothing here held them: a snapshot still being read
    // may, and it must not bring them back.
    _changed();
  }

  /// The favorite keys last kept, or null when none were ever listed.
  Set<String>? get favoriteKeys {
    _enterScope();
    final keys = _favoriteKeys;
    return keys == null ? null : Set.unmodifiable(keys);
  }

  /// Keeps [keys] in place of the favorites kept before.
  void putFavoriteKeys(Set<String> keys) {
    _enterScope();
    _favoriteKeys = {...keys};
    _changed();
  }

  /// Adds [key] to the favorites kept, or takes it out. Does nothing until a
  /// whole list has been kept: one toggle is not the user's favorites.
  void setFavorite(String key, {required bool isFavorite}) {
    _enterScope();
    final keys = _favoriteKeys;
    if (keys == null) return;
    if (isFavorite) {
      keys.add(key);
    } else {
      keys.remove(key);
    }
    _changed();
  }

  /// Forgets everything in memory. The snapshot on disk is the store's to
  /// forget: it is scoped, and cleared when the session ends.
  void clear() {
    _keptFor = null;
    _sort = null;
    _page = null;
    _favoriteKeys = null;
    _generation++;
  }

  void _changed() {
    _generation++;
    _write();
  }

  /// Writes what is kept now, in place of the last snapshot. Not awaited:
  /// the store queues writes and folds a burst of them into one.
  void _write() {
    final store = _store;
    // Settings are not read for a cache that keeps nothing on disk.
    final diskScope = store == null ? null : _diskScope();
    if (store == null || diskScope == null) return;
    final sort = _sort;
    final page = _page;
    final favorites = _favoriteKeys;
    unawaited(
      store.write(_snapshotName, {
        if (sort != null && page != null) ...{
          'sort': sort.$1.name,
          'order': sort.$2.name,
          'total': page.total,
          'pendingDates': page.pendingDates,
          'photos': [for (final photo in page.photos) photo.toJson()],
        },
        if (favorites != null &&
            favorites.length <= ListingSnapshotConfig.maxFavoriteKeys)
          'favoriteKeys': favorites.toList(),
      }, scope: diskScope),
    );
  }

  /// Reads the snapshot the last launch left for this Quark and account
  /// into the cache, once. Whatever this session has kept or changed since
  /// wins over it. Never throws.
  ///
  /// Not for awaiting before the first frame: start it early and look again
  /// once it completes.
  Future<void> hydrate() => _hydration ??= _hydrate();

  Future<void> _hydrate() async {
    final store = _store;
    // Settings are not read for a cache that keeps nothing on disk.
    final diskScope = store == null ? null : _diskScope();
    if (store == null || diskScope == null) return;
    _enterScope();
    final generation = _generation;
    final keptFor = _keptFor;
    final data = await store.read(_snapshotName, scope: diskScope);
    // Changed, or signed in as someone else, while the read was out.
    if (data == null ||
        generation != _generation ||
        diskScope != _diskScope() ||
        keptFor != scope) {
      return;
    }
    try {
      final json = data as Map<String, dynamic>;
      if (json['photos'] case final List<dynamic> photos) {
        _sort = (
          PhotoSortField.values.byName(json['sort'] as String),
          PhotoSortOrder.values.byName(json['order'] as String),
        );
        _page = (
          photos: List.unmodifiable([
            for (final photo in photos.take(PhotoGridConfig.maxCachedPhotos))
              PhotoItem.fromJson(photo as Map<String, dynamic>),
          ]),
          total: json['total'] as int,
          pendingDates: json['pendingDates'] as int,
        );
      }
      if (json['favoriteKeys'] case final List<dynamic> keys) {
        _favoriteKeys = {for (final key in keys) key as String};
      }
    } catch (e) {
      debugPrint('[photos_list_cache.dart] dropped a malformed snapshot: $e');
      _sort = null;
      _page = null;
      _favoriteKeys = null;
      unawaited(store.delete(_snapshotName));
    }
  }
}
