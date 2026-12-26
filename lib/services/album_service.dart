import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/models/album_export.dart';
import 'package:quark/models/album_share.dart';
import 'package:quark/models/auto_add_rule.dart';
import 'package:quark/models/collection_rules.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/kept_albums_store.dart';
import 'package:quark/utils/error_text.dart';

/// Calls `/api/v1/albums`: listing, creating, renaming, moving and deleting photo albums, adding photos to
/// them or removing them, and exporting albums or the library as copied files.
///
/// Every change that goes through drops what it made wrong in [AlbumsCache], so no caller has to (#1779), and is
/// announced on [changes].
///
/// With no connection to the Quark, the albums kept on this phone (#4222) still list, from what their last sync
/// saved, so a kept album opens offline.
class AlbumService with AuthenticatedService {
  static final AlbumService _instance = AlbumService._();
  AlbumService._();
  static AlbumService get instance => _instance;

  static final _changes = StreamController<int>.broadcast();

  /// The id of each album whose photos this app just changed: one joined or
  /// left it, or it was deleted. The Quark sends no event for these, so a
  /// kept album listens here to keep up with this phone's own edits.
  static Stream<int> get changes => _changes.stream;

  /// Whether [error] means the Quark could not be reached, rather than that
  /// it answered with a refusal.
  static bool _unreachable(Object error) =>
      error is! ApiException && error is Exception;

  /// api: none
  static Uri _apiUri(String path) =>
      apiBaseUri.replace(path: '$apiBasePath$path');

  /// The albums on the Quark, as a tree when [tree]. With the Quark out of
  /// reach, the albums kept on this phone instead, all at the top level;
  /// with none kept, the error.
  ///
  /// api: GET /api/v1/albums
  static Future<List<PhotoAlbum>> listAlbums({bool tree = false}) async {
    try {
      return await _fetchAlbums(tree: tree);
    } catch (e) {
      if (!_unreachable(e)) rethrow;
      final kept = KeptAlbumsStore.loaded.where(
        (album) => album.belongsTo(
          AppSettings.instance.activeHost,
          AppSettings.instance.username,
        ),
      );
      if (kept.isEmpty) rethrow;
      final now = DateTime.now();
      return [
        for (final album in kept)
          PhotoAlbum(
            id: album.albumId,
            name: album.name,
            createdAt: now,
            updatedAt: now,
            itemCount: album.items.length,
          ),
      ];
    }
  }

  /// api: GET /api/v1/albums
  static Future<List<PhotoAlbum>> _fetchAlbums({required bool tree}) async {
    final uri = _apiUri(
      '/albums',
    ).replace(queryParameters: tree ? {'tree': 'true'} : null);
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Failed to load albums');
    }
    final List<dynamic> data = json.decode(response.body) as List<dynamic>;
    return data
        .map((e) => PhotoAlbum.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// api: POST /api/v1/albums
  static Future<PhotoAlbum> createAlbum(String name, {int? parentId}) async {
    final body = <String, dynamic>{'name': name};
    if (parentId != null) body['parentId'] = parentId;
    final response = await instance.authenticatedPost(
      _apiUri('/albums'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode(body),
    );
    if (response.statusCode == 400 && name.contains('/')) {
      // A slash is the one 400 a name can earn; say so, not "Couldn't...".
      throw const MessageException(Errors.albumNameHasSlash);
    }
    if (response.statusCode != 201) {
      throw ApiException(response.statusCode, 'Failed to create album');
    }
    AlbumsCache.instance.dropAlbums();
    return PhotoAlbum.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// api: PATCH /api/v1/albums/{id}/rename
  static Future<PhotoAlbum> renameAlbum(int id, String name) async {
    final response = await instance.authenticatedPatch(
      _apiUri('/albums/$id/rename'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode({'name': name}),
    );
    if (response.statusCode == 400 && name.contains('/')) {
      // A slash is the one 400 a name can earn; say so, not "Couldn't...".
      throw const MessageException(Errors.albumNameHasSlash);
    }
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Failed to rename album');
    }
    AlbumsCache.instance.dropAlbums();
    return PhotoAlbum.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// api: DELETE /api/v1/albums/{id}
  static Future<void> deleteAlbum(int id) async {
    final response = await instance.authenticatedDelete(_apiUri('/albums/$id'));
    if (response.statusCode != 204) {
      throw ApiException(response.statusCode, 'Failed to delete album');
    }
    AlbumsCache.instance
      ..dropAlbums()
      ..dropItems(id);
    _changes.add(id);
  }

  /// Makes a rule-based collection (#3570): from [preset] (`screenshots` or
  /// `documents`), or named [name] with [rules]. Starting a preset the
  /// account already has answers the one it has.
  ///
  /// api: POST /api/v1/albums
  static Future<PhotoAlbum> createCollection({
    String? preset,
    String name = '',
    CollectionRules? rules,
  }) async {
    final response = await instance.authenticatedPost(
      _apiUri('/albums'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode({
        'preset': ?preset,
        if (preset == null) 'name': name,
        if (preset == null) 'rules': rules?.toJson() ?? const {},
      }),
    );
    if (response.statusCode == 400 && name.contains('/')) {
      throw const MessageException(Errors.albumNameHasSlash);
    }
    if (response.statusCode != 201 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Failed to create collection');
    }
    AlbumsCache.instance.dropAlbums();
    return PhotoAlbum.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Replaces the rules of the collection [id].
  ///
  /// api: PUT /api/v1/albums/{id}/rules
  static Future<PhotoAlbum> setCollectionRules(
    int id,
    CollectionRules rules,
  ) async {
    final response = await instance.authenticatedPut(
      _apiUri('/albums/$id/rules'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode(rules.toJson()),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Failed to save the rules');
    }
    AlbumsCache.instance
      ..dropAlbums()
      ..dropItems(id);
    _changes.add(id);
    return PhotoAlbum.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Gives the album [id] the auto-add rule [rule] (#3568), or replaces it,
  /// paused when [paused]. The Quark fills the album before it answers.
  ///
  /// api: PUT /api/v1/albums/{id}/auto-add
  static Future<PhotoAlbum> setAutoAdd(
    int id,
    AutoAddRule rule, {
    bool paused = false,
  }) async {
    final response = await instance.authenticatedPut(
      _apiUri('/albums/$id/auto-add'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode({...rule.toJson(), 'paused': paused}),
    );
    return _autoAddChanged(id, response, 'Failed to save the auto-add rule');
  }

  /// Removes the album [id]'s auto-add rule; the photos it added stay.
  ///
  /// api: DELETE /api/v1/albums/{id}/auto-add
  static Future<PhotoAlbum> removeAutoAdd(int id) async {
    final response = await instance.authenticatedDelete(
      _apiUri('/albums/$id/auto-add'),
    );
    return _autoAddChanged(id, response, 'Failed to remove the auto-add rule');
  }

  /// Reads the album an auto-add change answered with, after dropping what
  /// the change made stale.
  static PhotoAlbum _autoAddChanged(
    int id,
    http.Response response,
    String context,
  ) {
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, context);
    }
    AlbumsCache.instance
      ..dropAlbums()
      ..dropItems(id);
    _changes.add(id);
    return PhotoAlbum.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Makes the collection [id] an ordinary album holding the photos it
  /// holds now.
  ///
  /// api: POST /api/v1/albums/{id}/convert
  static Future<PhotoAlbum> convertCollection(int id) async {
    final response = await instance.authenticatedPost(
      _apiUri('/albums/$id/convert'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Failed to convert collection');
    }
    AlbumsCache.instance
      ..dropAlbums()
      ..dropItems(id);
    _changes.add(id);
    return PhotoAlbum.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// The photos taken out of the collection [id] by hand.
  ///
  /// api: GET /api/v1/albums/{id}/exclusions
  static Future<List<CollectionExclusion>> listCollectionExclusions(
    int id,
  ) async {
    final response = await instance.authenticatedGet(
      _apiUri('/albums/$id/exclusions'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Failed to list exclusions');
    }
    return [
      for (final e in json.decode(response.body) as List<dynamic>)
        CollectionExclusion.fromJson(e as Map<String, dynamic>),
    ];
  }

  /// Puts a photo taken out of the collection [id] back in it.
  ///
  /// api: DELETE /api/v1/albums/{id}/exclusions
  static Future<void> restoreCollectionExclusion(
    int id,
    CollectionExclusion photo,
  ) async {
    final response = await instance.authenticatedDelete(
      _apiUri('/albums/$id/exclusions'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode({
        'deviceSerial': photo.deviceSerial,
        'relPath': photo.relPath,
      }),
    );
    if (response.statusCode != 204) {
      throw ApiException(response.statusCode, 'Failed to put the photo back');
    }
    AlbumsCache.instance
      ..dropAlbums()
      ..dropItems(id);
    _changes.add(id);
  }

  /// The photos in [albumId], in [sort] and [order], narrowed by [filter]
  /// (#3567). With the Quark out of reach, a kept album's photos as its last
  /// sync listed them; any other album's, the error. A filtered listing
  /// fails too: the kept copy cannot tell which photos are starred or carry
  /// a tag.
  ///
  /// api: GET /api/v1/albums/{id}/items
  static Future<List<PhotoAlbumItem>> listAlbumItems(
    int albumId, {
    PhotoSortField sort = PhotoSortField.added,
    PhotoSortOrder order = PhotoSortOrder.desc,
    PhotoFilter filter = PhotoFilter.none,
  }) async {
    try {
      return await fetchAlbumItems(
        albumId,
        sort: sort,
        order: order,
        filter: filter,
      );
    } catch (e) {
      if (!_unreachable(e) || !filter.isEmpty) rethrow;
      final kept = KeptAlbumsStore.find(
        albumId,
        host: AppSettings.instance.activeHost,
        account: AppSettings.instance.username,
      );
      if (kept == null) rethrow;
      return kept.items;
    }
  }

  /// The photos in [albumId] from the Quark, with no offline fallback: what
  /// a kept album syncs from. [filter] keeps the caller's favorites, the
  /// photos carrying every one of its tags, and file names containing its
  /// `q`.
  ///
  /// api: GET /api/v1/albums/{id}/items
  static Future<List<PhotoAlbumItem>> fetchAlbumItems(
    int albumId, {
    PhotoSortField sort = PhotoSortField.added,
    PhotoSortOrder order = PhotoSortOrder.desc,
    PhotoFilter filter = PhotoFilter.none,
  }) async {
    final response = await instance.authenticatedGet(
      _apiUri('/albums/$albumId/items').replace(
        // Stack ids are always asked for; the grid folds them or not by a
        // setting on this device (#4184).
        queryParameters: {
          'sort': sort.apiValue,
          'order': order.apiValue,
          'stacks': 'true',
          ...filter.queryParameters,
        },
      ),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Failed to load album items');
    }
    final List<dynamic> data = json.decode(response.body) as List<dynamic>;
    return data
        .map((e) => PhotoAlbumItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Adds the photo at [relPath] on [deviceSerial] to [albumId]. Answers
  /// whether it was new to the album: the Quark answers 200 for a photo
  /// already in it, which changes nothing (#3361).
  ///
  /// api: POST /api/v1/albums/{id}/items
  static Future<bool> addPhotoToAlbum(
    int albumId, {
    required String deviceSerial,
    required String relPath,
  }) async {
    final response = await instance.authenticatedPost(
      _apiUri('/albums/$albumId/items'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode({'deviceSerial': deviceSerial, 'relPath': relPath}),
    );
    if (response.statusCode == 200) return false;
    if (response.statusCode != 201) {
      throw ApiException(response.statusCode, 'Failed to add photo to album');
    }
    // The tree carries the album's count, which is now one short.
    AlbumsCache.instance
      ..dropAlbums()
      ..dropItems(albumId);
    _changes.add(albumId);
    return true;
  }

  /// api: DELETE /api/v1/albums/{id}/items
  static Future<void> removePhotoFromAlbum(
    int albumId, {
    required String deviceSerial,
    required String relPath,
  }) async {
    final response = await instance.authenticatedDelete(
      _apiUri('/albums/$albumId/items'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode({'deviceSerial': deviceSerial, 'relPath': relPath}),
    );
    if (response.statusCode != 204) {
      throw ApiException(
        response.statusCode,
        'Failed to remove photo from album',
      );
    }
    AlbumsCache.instance
      ..dropAlbums()
      ..dropItems(albumId);
    _changes.add(albumId);
  }

  /// Makes the photo at [relPath] on [deviceSerial] the cover of [albumId]
  /// (#4194), and answers the album with it.
  ///
  /// api: PUT /api/v1/albums/{id}/cover
  static Future<PhotoAlbum> setAlbumCover(
    int albumId, {
    required String deviceSerial,
    required String relPath,
  }) async {
    final response = await instance.authenticatedPut(
      _apiUri('/albums/$albumId/cover'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode({'deviceSerial': deviceSerial, 'relPath': relPath}),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Failed to set the album cover');
    }
    AlbumsCache.instance.dropAlbums();
    _changes.add(albumId);
    return PhotoAlbum.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Saves [itemIds], album item ids, as the custom order of [albumId]
  /// (#4194). An item left out keeps its place.
  ///
  /// api: PUT /api/v1/albums/{id}/order
  static Future<void> reorderAlbum(int albumId, List<int> itemIds) async {
    final response = await instance.authenticatedPut(
      _apiUri('/albums/$albumId/order'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode({'itemIds': itemIds}),
    );
    if (response.statusCode != 204) {
      throw ApiException(response.statusCode, 'Failed to save the order');
    }
    AlbumsCache.instance.dropItems(albumId);
  }

  /// Queues an export of [albumIds], each with its sub-albums, or of the
  /// whole library when [library] is true, into a new folder the Quark makes
  /// inside [folder] on the drive [deviceSerial] (empty is the internal
  /// drive). Nothing in the library or the albums changes (#3501).
  ///
  /// Throws an [ApiException] when the Quark refuses: 400 when nothing was
  /// chosen, 403 when the account can't add files to [folder], 404 when an
  /// album or the folder is not there.
  ///
  /// api: POST /api/v1/albums/exports
  static Future<QueuedAlbumExport> startExport({
    List<int> albumIds = const [],
    bool library = false,
    required String deviceSerial,
    required String folder,
  }) async {
    final response = await instance.authenticatedPost(
      _apiUri('/albums/exports'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode({
        'albumIds': library ? const <int>[] : albumIds,
        'library': library,
        'deviceSerial': deviceSerial,
        'folder': folder,
      }),
    );
    if (response.statusCode != 202) {
      throw ApiException(response.statusCode, 'Failed to start photo export');
    }
    return QueuedAlbumExport.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// What export job [jobId] has copied and which photos it could not.
  ///
  /// api: GET /api/v1/albums/exports/{jobId}
  static Future<AlbumExportSummary> exportSummary(int jobId) async {
    final response = await instance.authenticatedGet(
      _apiUri('/albums/exports/$jobId'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Failed to load photo export');
    }
    return AlbumExportSummary.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Lists every household account [albumId] is shared with (#1952).
  ///
  /// api: GET /api/v1/albums/{id}/shares
  static Future<AlbumShares> listAlbumShares(int albumId) async {
    final response = await instance.authenticatedGet(
      _apiUri('/albums/$albumId/shares'),
    );
    throwUnlessOk(response, 'load album sharing');
    return AlbumShares.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Shares [albumId] with the household account [userId] at [role] (`viewer`
  /// or `contributor`), or updates their role (#1952).
  ///
  /// api: PUT /api/v1/albums/{id}/shares
  static Future<AlbumShares> setAlbumShare(
    int albumId, {
    required int userId,
    String role = 'viewer',
  }) async {
    final response = await instance.authenticatedPut(
      _apiUri('/albums/$albumId/shares'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode({'userId': userId, 'role': role}),
    );
    throwUnlessOk(response, 'share the album');
    AlbumsCache.instance.dropAlbums();
    _changes.add(albumId);
    return AlbumShares.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Stops sharing [albumId] with the household account [userId] (#1952).
  ///
  /// api: DELETE /api/v1/albums/{id}/shares/{userId}
  static Future<AlbumShares> revokeAlbumShare(
    int albumId, {
    required int userId,
  }) async {
    final response = await instance.authenticatedDelete(
      _apiUri('/albums/$albumId/shares/$userId'),
    );
    throwUnlessOk(response, 'stop sharing the album');
    AlbumsCache.instance.dropAlbums();
    _changes.add(albumId);
    return AlbumShares.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }
}
