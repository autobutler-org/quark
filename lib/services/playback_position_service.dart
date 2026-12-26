import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/audiobook_manifest.dart';
import 'package:quark/models/in_progress_video.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/models/theater.dart';
import 'package:quark/models/up_next_episode.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show ChapterItem, MusicBookmarkItem;

/// The video resume API: `/api/v1/playback`, with the chapters and the next
/// episode the player shows. Every call but [listInProgress] and [theater]
/// addresses one file by its files-relative path and its
/// device's serial, where a null or empty serial is the internal drive. The state is kept per
/// signed-in user.
///
/// A refusal throws [ApiException]; the status code is what [Errors] reads.
class PlaybackPositionService with AuthenticatedService {
  PlaybackPositionService._();
  static final PlaybackPositionService instance = PlaybackPositionService._();

  static const _path = '$apiBasePath/playback';
  static const _json = {'Content-Type': 'application/json'};

  /// The stored state of the video at [relPath]; a zero state when the Quark
  /// holds nothing for it.
  ///
  /// api: GET /api/v1/playback
  static Future<PlaybackPosition> get(String relPath, {String? serial}) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: _path,
        queryParameters: {'relPath': relPath, 'deviceSerial': serial ?? ''},
      ),
    );
    return _parse(response, 'load the playback position');
  }

  /// Stores how far playback has reached and returns the state as stored. The
  /// Quark decides whether [position] is near enough the end to count as
  /// watched, so the caller adopts what comes back.
  ///
  /// api: PUT /api/v1/playback
  static Future<PlaybackPosition> save(
    String relPath, {
    String? serial,
    required Duration position,
    required Duration duration,
  }) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.replace(path: _path),
      headers: _json,
      body: jsonEncode({
        'relPath': relPath,
        'deviceSerial': serial ?? '',
        'positionMs': position.inMilliseconds,
        'durationMs': duration.inMilliseconds,
      }),
    );
    return _parse(response, 'save the playback position');
  }

  /// Marks the video watched or unwatched and returns the state as stored.
  /// Unwatched clears the stored position too.
  ///
  /// api: PUT /api/v1/playback/watched
  static Future<PlaybackPosition> setWatched(
    String relPath, {
    String? serial,
    required bool watched,
  }) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.replace(path: '$_path/watched'),
      headers: _json,
      body: jsonEncode({
        'relPath': relPath,
        'deviceSerial': serial ?? '',
        'watched': watched,
      }),
    );
    return _parse(response, 'set the watched state');
  }

  /// The signed-in user's started, unfinished items of [kind] (`video` or
  /// `audio`), most recently played first, at most [limit] of them. The Quark
  /// leaves out items that are gone or that the user can no longer read.
  ///
  /// api: GET /api/v1/playback/in-progress
  static Future<List<InProgressVideo>> listInProgress({
    int limit = 20,
    String kind = 'video',
  }) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: '$_path/in-progress',
        queryParameters: {'limit': '$limit', 'kind': kind},
      ),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        response.statusCode,
        'Failed to list in-progress items',
      );
    }
    return (jsonDecode(response.body) as List<dynamic>)
        .whereType<Map<String, dynamic>>()
        .map(InProgressVideo.fromJson)
        .toList(growable: false);
  }

  /// Convenience wrapper listing started audiobooks and long audio for
  /// Continue listening (#4932).
  ///
  /// api: none
  static Future<List<InProgressVideo>> listInProgressAudio({int limit = 20}) =>
      listInProgress(limit: limit, kind: 'audio');

  /// Returns the playback manifest for a single-file or folder audiobook at
  /// [relPath] on [serial] (#4932).
  ///
  /// api: GET /api/v1/playback/audiobook
  static Future<AudiobookManifest> audiobook(
    String relPath, {
    String? serial,
  }) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: '$_path/audiobook',
        queryParameters: {'relPath': relPath, 'deviceSerial': serial ?? ''},
      ),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load audiobook');
    }
    return AudiobookManifest.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// The films and shows in every folder named Movies or TV that the
  /// signed-in user can read, grouped by their names, with the user's state
  /// on each video (#4709).
  ///
  /// api: GET /api/v1/playback/theater
  static Future<Theater> theater() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(path: '$_path/theater'),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load the theater');
    }
    return Theater.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
  }

  /// The chapters of the video at [relPath], in start order, from the
  /// chapter file beside it (`Movie.chapters.xml`, `.txt` or `.vtt`); empty
  /// when it has none (#4711).
  ///
  /// api: GET /api/v1/playback/chapters
  static Future<List<ChapterItem>> chapters(
    String relPath, {
    String? serial,
  }) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: '$_path/chapters',
        queryParameters: {'relPath': relPath, 'deviceSerial': serial ?? ''},
      ),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load chapters');
    }
    return [
      for (final chapter
          in (jsonDecode(response.body) as List<dynamic>)
              .whereType<Map<String, dynamic>>())
        ChapterItem(
          start: Duration(
            milliseconds: (chapter['startMs'] as num?)?.toInt() ?? 0,
          ),
          title: chapter['title'] as String? ?? '',
        ),
    ];
  }

  /// The episode after the video at [relPath] in its show, or null when it
  /// is not an episode in a TV library or nothing readable follows it
  /// (#4711).
  ///
  /// api: GET /api/v1/playback/next
  static Future<UpNextEpisode?> nextEpisode(
    String relPath, {
    String? serial,
  }) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: '$_path/next',
        queryParameters: {'relPath': relPath, 'deviceSerial': serial ?? ''},
      ),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        response.statusCode,
        'Failed to load the next episode',
      );
    }
    return UpNextEpisode.fromResponse(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// The signed-in user's bookmarks in the audio file at [relPath], in the
  /// order they come in it (#4931).
  ///
  /// api: GET /api/v1/playback/bookmarks
  static Future<List<MusicBookmarkItem>> bookmarks(
    String relPath, {
    String? serial,
  }) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: '$_path/bookmarks',
        queryParameters: {'relPath': relPath, 'deviceSerial': serial ?? ''},
      ),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load bookmarks');
    }
    return (jsonDecode(response.body) as List<dynamic>)
        .whereType<Map<String, dynamic>>()
        .map(_bookmark)
        .toList(growable: false);
  }

  /// Bookmarks [position] in the audio file at [relPath] for the signed-in
  /// user, with [note], and returns the bookmark as stored.
  ///
  /// api: POST /api/v1/playback/bookmarks
  static Future<MusicBookmarkItem> addBookmark(
    String relPath, {
    String? serial,
    required Duration position,
    String note = '',
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.replace(path: '$_path/bookmarks'),
      headers: _json,
      body: jsonEncode({
        'relPath': relPath,
        'deviceSerial': serial ?? '',
        'positionMs': position.inMilliseconds,
        'note': note,
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to add a bookmark');
    }
    return _bookmark(jsonDecode(response.body) as Map<String, dynamic>);
  }

  /// Deletes the signed-in user's bookmark [id].
  ///
  /// api: DELETE /api/v1/playback/bookmarks/{id}
  static Future<void> deleteBookmark(int id) async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.replace(path: '$_path/bookmarks/$id'),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to delete a bookmark');
    }
  }

  static MusicBookmarkItem _bookmark(Map<String, dynamic> json) =>
      MusicBookmarkItem(
        id: (json['id'] as num?)?.toInt() ?? 0,
        position: Duration(
          milliseconds: (json['positionMs'] as num?)?.toInt() ?? 0,
        ),
        note: json['note'] as String? ?? '',
      );

  static PlaybackPosition _parse(http.Response response, String context) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to $context');
    }
    return PlaybackPosition.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }
}
