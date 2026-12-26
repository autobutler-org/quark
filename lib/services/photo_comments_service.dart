import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/photo_comments.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';

/// Comments and reactions on photos in shared albums, under
/// `/api/v1/albums/{id}/comments` and `/api/v1/albums/{id}/items/{itemId}`
/// (#4182). Every change answers the photo's comments and reactions as they
/// stand afterwards.
class PhotoCommentsService with AuthenticatedService {
  PhotoCommentsService._();

  /// Singleton service instance.
  static final PhotoCommentsService instance = PhotoCommentsService._();

  /// Counts the comments and reactions on each photo of [albumId] that has
  /// any, by album item id.
  ///
  /// api: GET /api/v1/albums/{id}/comments
  static Future<Map<int, PhotoCommentSummary>> summaries(int albumId) async {
    final response = await instance.authenticatedGet(
      _uri('/albums/$albumId/comments'),
    );
    throwUnlessOk(response, 'load comment counts');
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return {
      for (final item in (body['items'] as List<dynamic>? ?? const []))
        (item as Map<String, dynamic>)['itemId'] as int:
            PhotoCommentSummary.fromJson(item),
    };
  }

  /// Lists the comments and reactions on the album item [itemId].
  ///
  /// api: GET /api/v1/albums/{id}/items/{itemId}/comments
  static Future<PhotoCommentThread> thread(int albumId, int itemId) async =>
      _thread(
        await instance.authenticatedGet(_item(albumId, itemId, '/comments')),
        'load comments',
      );

  /// Adds a comment with [text] under the album item [itemId].
  ///
  /// api: POST /api/v1/albums/{id}/items/{itemId}/comments
  static Future<PhotoCommentThread> add(
    int albumId,
    int itemId,
    String text,
  ) async => _thread(
    await instance.authenticatedPost(
      _item(albumId, itemId, '/comments'),
      headers: _json,
      body: jsonEncode({'text': text}),
    ),
    'send the comment',
  );

  /// Replaces the text of this account's own comment [commentId].
  ///
  /// api: PATCH /api/v1/albums/{id}/items/{itemId}/comments/{commentId}
  static Future<PhotoCommentThread> edit(
    int albumId,
    int itemId,
    int commentId,
    String text,
  ) async => _thread(
    await instance.authenticatedPatch(
      _item(albumId, itemId, '/comments/$commentId'),
      headers: _json,
      body: jsonEncode({'text': text}),
    ),
    'change the comment',
  );

  /// Deletes the comment [commentId].
  ///
  /// api: DELETE /api/v1/albums/{id}/items/{itemId}/comments/{commentId}
  static Future<PhotoCommentThread> delete(
    int albumId,
    int itemId,
    int commentId,
  ) async => _thread(
    await instance.authenticatedDelete(
      _item(albumId, itemId, '/comments/$commentId'),
    ),
    'delete the comment',
  );

  /// Sets this account's reaction on the album item [itemId] to [reaction],
  /// as the API spells it, or takes it off for null.
  ///
  /// api: PUT /api/v1/albums/{id}/items/{itemId}/reaction
  /// api: DELETE /api/v1/albums/{id}/items/{itemId}/reaction
  static Future<PhotoCommentThread> react(
    int albumId,
    int itemId,
    String? reaction,
  ) async {
    final uri = _item(albumId, itemId, '/reaction');
    return _thread(
      reaction == null
          ? await instance.authenticatedDelete(uri)
          : await instance.authenticatedPut(
              uri,
              headers: _json,
              body: jsonEncode({'reaction': reaction}),
            ),
      'save your reaction',
    );
  }

  /// Records that this account has looked at the comments on [itemId], so
  /// they stop counting as new.
  ///
  /// api: PUT /api/v1/albums/{id}/items/{itemId}/comments/seen
  static Future<void> markSeen(int albumId, int itemId) async {
    final response = await instance.authenticatedPut(
      _item(albumId, itemId, '/comments/seen'),
    );
    throwUnlessOk(response, 'mark comments seen');
  }

  static const _json = {'Content-Type': 'application/json'};

  /// api: none
  static Uri _uri(String path) => apiBaseUri.resolve('$apiBasePath$path');

  /// api: none
  static Uri _item(int albumId, int itemId, String path) =>
      _uri('/albums/$albumId/items/$itemId$path');

  /// api: none
  static PhotoCommentThread _thread(http.Response response, String action) {
    throwUnlessOk(response, action);
    return PhotoCommentThread.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }
}
