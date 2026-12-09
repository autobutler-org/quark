import 'dart:math' as math;

import 'package:quark/models/paginated_photos_response.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/services/app_settings.dart';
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
  PhotosListCache({String Function()? scope})
    : _scope = scope ?? (() => accountScope);

  /// The cache every Photos page shares.
  static final instance = PhotosListCache();

  final String Function() _scope;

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
  }

  /// Forgets the photos at [paths], each a drive serial (`''` for the
  /// internal drive) and a path, wherever they sit in the kept page or the
  /// kept favorite keys, and counts them out of its total. An archived or
  /// private photo has left the library (#4487), so the next visit must not
  /// draw it on its first frame while the refresh runs.
  void dropPhotos(Iterable<({String serial, String relPath})> paths) {
    _enterScope();
    final page = _page;
    final favorites = _favoriteKeys;
    if (page == null && favorites == null) return;
    String key(String serial, String relPath) =>
        '$serial:${relPath.replaceAll(RegExp(r'^/+|/+$'), '')}';
    final gone = {for (final path in paths) key(path.serial, path.relPath)};
    if (gone.isEmpty) return;
    if (favorites != null) {
      favorites.removeWhere((fav) {
        final sep = fav.indexOf(':');
        if (sep < 0) return false;
        return gone.contains(
          key(fav.substring(0, sep), fav.substring(sep + 1)),
        );
      });
    }
    if (page == null) return;
    final kept = [
      for (final photo in page.photos)
        if (!gone.contains(key(photo.serial, photo.relPath))) photo,
    ];
    if (kept.length == page.photos.length) return;
    _page = (
      photos: List.unmodifiable(kept),
      total: math.max(0, page.total - (page.photos.length - kept.length)),
      pendingDates: page.pendingDates,
    );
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
  }

  /// Forgets everything.
  void clear() {
    _keptFor = null;
    _sort = null;
    _page = null;
    _favoriteKeys = null;
  }
}
