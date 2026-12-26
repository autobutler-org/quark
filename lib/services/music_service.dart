import 'dart:convert';
import 'dart:typed_data';

import 'package:quark/models/classical_music.dart';
import 'package:quark/models/music_album.dart';
import 'package:quark/models/music_artist.dart';
import 'package:quark/models/music_gain.dart';
import 'package:quark/models/music_genre.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_lyrics.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_status.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/music_track_tags.dart';
import 'package:quark/models/playlist_io.dart';
import 'package:quark/models/smart_playlist.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One search hit: the track, and the tag that matched with the matched
/// terms in `<b>…</b>`.
typedef MusicSearchHit = ({MusicTrack track, String snippet});

/// The music library API under `/api/v1/music`: the songs, albums, artists
/// and genres the signed-in user can read, search over them, a track's
/// lyrics, the library's scan status, queuing a rescan, and reporting what
/// this device plays.
class MusicService with AuthenticatedService {
  MusicService._();
  static final MusicService instance = MusicService._();

  /// The most the Quark answers in one page.
  static const int _pageSize = 200;

  /// Lists the music albums, ordered by album artist and title, every page
  /// of them. [artist] keeps one album artist's albums.
  ///
  /// api: GET /api/v1/music/albums
  static Future<List<MusicAlbum>> listAlbums({String? artist}) async => [
    for (final album in await _pages('$apiBasePath/music/albums', 'albums', {
      'artist': ?artist,
    }, 'list music albums'))
      MusicAlbum.fromJson(album),
  ];

  /// Lists the tracks, every page of them, in album order: album, disc,
  /// then track. [albumKey], [artist] (the album artist), [genre], [workKey],
  /// [recordingKey], and [composer] keep only the matching ones.
  ///
  /// api: GET /api/v1/music/tracks
  static Future<List<MusicTrack>> listTracks({
    String? albumKey,
    String? artist,
    String? genre,
    String? workKey,
    String? recordingKey,
    String? composer,
  }) async => [
    for (final track in await _pages('$apiBasePath/music/tracks', 'tracks', {
      'albumKey': ?albumKey,
      'artist': ?artist,
      'genre': ?genre,
      'workKey': ?workKey,
      'recordingKey': ?recordingKey,
      'composer': ?composer,
    }, 'list music tracks'))
      MusicTrack.fromJson(track),
  ];

  /// Lists the tracks of the album [albumKey] in album order: disc, then
  /// track.
  ///
  /// api: none
  static Future<List<MusicTrack>> listAlbumTracks(String albumKey) =>
      listTracks(albumKey: albumKey);

  /// Lists the album artists, every page of them, by name.
  ///
  /// api: GET /api/v1/music/artists
  static Future<List<MusicArtist>> listArtists() async => [
    for (final artist in await _pages(
      '$apiBasePath/music/artists',
      'artists',
      const {},
      'list music artists',
    ))
      MusicArtist.fromJson(artist),
  ];

  /// Lists the genres by name.
  ///
  /// api: GET /api/v1/music/genres
  static Future<List<MusicGenre>> listGenres() async {
    final json = await _get(
      '$apiBasePath/music/genres',
      const {},
      'list genres',
    );
    return [
      for (final genre in _list(json['genres'])) MusicGenre.fromJson(genre),
    ];
  }

  /// Lists credited classical composers, every page of them, sorted by sort
  /// name when tagged and by display name otherwise (#2995).
  ///
  /// api: GET /api/v1/music/composers
  static Future<List<MusicComposer>> listComposers() async => [
    for (final composer in await _pages(
      '$apiBasePath/music/composers',
      'composers',
      const {},
      'list composers',
    ))
      MusicComposer.fromJson(composer),
  ];

  /// Lists grouped classical works, every page of them, optionally filtered
  /// to one [composer] (#2995).
  ///
  /// api: GET /api/v1/music/works
  static Future<List<MusicWork>> listWorks({String? composer}) async => [
    for (final work in await _pages('$apiBasePath/music/works', 'works', {
      'composer': ?composer,
    }, 'list works'))
      MusicWork.fromJson(work),
  ];

  /// Returns one classical work together with every recording the caller can
  /// read, each with its movement tracks in playback order (#2995).
  ///
  /// api: GET /api/v1/music/works/{workKey}
  static Future<MusicWorkDetail> getWork(String workKey) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        pathSegments: [...apiBasePathSegments, 'music', 'works', workKey],
      ),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load classical work');
    }
    return MusicWorkDetail.fromJson(_decodeMap(response.body));
  }

  /// Returns a multi-role view for one musician across composer, conductor,
  /// ensemble, soloist, performer, and album artist credits (#2995).
  ///
  /// api: GET /api/v1/music/people/{name}
  static Future<MusicPersonDetail> getPerson(String name) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        pathSegments: [...apiBasePathSegments, 'music', 'people', name],
      ),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load musician');
    }
    return MusicPersonDetail.fromJson(_decodeMap(response.body));
  }

  /// Lists the signed-in user's played tracks ordered by [sort].
  ///
  /// api: GET /api/v1/music/history
  static Future<List<MusicHistoryEntry>> listHistory({
    MusicHistorySort sort = MusicHistorySort.recent,
    int? limit,
  }) async {
    final json = await _get('$apiBasePath/music/history', {
      'sort': sort.param,
      if (limit != null) 'limit': '$limit',
    }, 'list music history');
    return [
      for (final entry in _list(json['tracks']))
        MusicHistoryEntry.fromJson(entry),
    ];
  }

  /// Records a completed play for the track at [relPath] on [serial] (null for
  /// the internal drive).
  ///
  /// api: POST /api/v1/music/plays
  static Future<void> recordPlay({
    required String? serial,
    required String relPath,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.replace(path: '$apiBasePath/music/plays'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'serial': serial ?? '', 'relPath': relPath}),
    );
    if (response.statusCode != 204 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'record music play');
    }
  }

  /// Searches the library's tags for [query], best match first.
  ///
  /// api: GET /api/v1/music/search
  static Future<List<MusicSearchHit>> search(String query) async {
    final json = await _get('$apiBasePath/music/search', {
      'q': query,
      'limit': '$_pageSize',
    }, 'search music');
    return [
      for (final hit in _list(json['results']))
        (
          track: MusicTrack.fromJson(
            hit['track'] is Map<String, dynamic>
                ? hit['track'] as Map<String, dynamic>
                : const {},
          ),
          snippet: hit['snippet']?.toString() ?? '',
        ),
    ];
  }

  /// The library's track count and whether a scan is under way.
  ///
  /// api: GET /api/v1/music/status
  static Future<MusicStatus> status() async => MusicStatus.fromJson(
    await _get('$apiBasePath/music/status', const {}, 'read music status'),
  );

  /// The lyrics of the audio file at [relPath] on the drive [serial] (null
  /// for the internal one), plus whether the caller can edit or embed lyrics
  /// for it. When the track has no lyrics, `hasLyrics` is false and `lines` is
  /// empty. The Quark reads them from its own files and looks nothing up
  /// online.
  ///
  /// api: GET /api/v1/music/lyrics
  static Future<MusicLyrics> lyrics({
    required String relPath,
    String? serial,
  }) async {
    final json = await _get('$apiBasePath/music/lyrics', {
      'relPath': relPath,
      'serial': ?serial,
    }, 'read lyrics');
    return MusicLyrics.fromResponse(json);
  }

  /// Saves [text] as the lyrics of the audio file at [relPath] on the drive
  /// [serial] (null for the internal one), in a lyrics file beside it, and
  /// returns the lyrics as the Quark now reads them. [text] is one line per
  /// line, plain or with a `[mm:ss.xx]` time before each. The audio file is
  /// not changed.
  ///
  /// api: PUT /api/v1/music/lyrics
  static Future<MusicLyrics> saveLyrics({
    required String relPath,
    required String text,
    String? serial,
  }) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.replace(path: '$apiBasePath/music/lyrics'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'serial': serial ?? '',
        'relPath': relPath,
        'text': text,
      }),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'save lyrics');
    }
    final decoded = jsonDecode(response.body);
    return MusicLyrics.fromResponse(
      decoded is Map<String, dynamic> ? decoded : const {},
    );
  }

  /// Moves the lyrics file beside the audio file at [relPath] on the drive
  /// [serial] (null for the internal one) to the trash. Lyrics inside the
  /// audio file itself stay.
  ///
  /// api: DELETE /api/v1/music/lyrics
  static Future<void> deleteLyrics({
    required String relPath,
    String? serial,
  }) async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.replace(
        path: '$apiBasePath/music/lyrics',
        queryParameters: {'relPath': relPath, 'serial': ?serial},
      ),
    );
    if (response.statusCode != 204 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'remove lyrics');
    }
  }

  /// The ReplayGain values in the tags of the audio file at [relPath] on the
  /// drive [serial] (null for the internal one), or null when it has none.
  ///
  /// api: GET /api/v1/music/gain
  static Future<MusicGain?> gain({
    required String relPath,
    String? serial,
  }) async {
    final json = await _get('$apiBasePath/music/gain', {
      'relPath': relPath,
      'serial': ?serial,
    }, 'read gain');
    final gain = json['gain'];
    return gain is Map<String, dynamic> ? MusicGain.fromJson(gain) : null;
  }

  /// Reads the live embedded tags of the audio file at [relPath] on [serial]
  /// (null or empty for the internal drive), without library fallbacks (#4370).
  ///
  /// api: GET /api/v1/music/tags
  static Future<MusicTrackTags> readTags({
    required String relPath,
    String? serial,
  }) async {
    final json = await _get('$apiBasePath/music/tags', {
      'relPath': relPath,
      if (serial != null && serial.isNotEmpty) 'serial': serial,
    }, 'read track info');
    return MusicTrackTags.fromJson(json);
  }

  /// Writes only the non-null fields of [patch] into the embedded tags of
  /// [tracks] or every track in [albumKey], snapshots internal-drive files
  /// first, reindexes them, and returns the updated tracks (#4370).
  ///
  /// api: PATCH /api/v1/music/tags
  static Future<List<MusicTrack>> updateTags({
    List<({String serial, String relPath})>? tracks,
    String? albumKey,
    required MusicTagPatch patch,
  }) async {
    final body = <String, Object>{
      if (tracks != null && tracks.isNotEmpty)
        'tracks': [
          for (final t in tracks) {'serial': t.serial, 'relPath': t.relPath},
        ],
      if (albumKey != null && albumKey.isNotEmpty) 'albumKey': albumKey,
      ...patch.toJson(),
    };
    final response = await instance.authenticatedPatch(
      apiBaseUri.replace(path: '$apiBasePath/music/tags'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(body),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'save track info');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) return const [];
    return [
      for (final item in _list(decoded['updated'])) MusicTrack.fromJson(item),
    ];
  }

  /// Queues a scan of every drive's music, for an admin. Its progress shows
  /// through the usual `job_*` events.
  ///
  /// api: POST /api/v1/music/rescan
  static Future<void> rescan() async {
    final response = await instance.authenticatedPost(
      apiBaseUri.replace(path: '$apiBasePath/music/rescan'),
    );
    if (response.statusCode != 202 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'rescan music');
    }
  }

  /// Tells the Quark which track this player has open, where it is in it and
  /// whether it is paused, so a photo frame signed in as this account can
  /// show it (#4720). [serial] is the drive, null for the internal one.
  ///
  /// api: PUT /api/v1/music/now-playing
  static Future<void> reportNowPlaying({
    required String? serial,
    required String relPath,
    required int positionMs,
    required int durationMs,
    required bool paused,
  }) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.replace(path: '$apiBasePath/music/now-playing'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'serial': serial ?? '',
        'relPath': relPath,
        'positionMs': positionMs,
        'durationMs': durationMs,
        'paused': paused,
      }),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'report now playing');
    }
  }

  /// Tells the Quark this player stopped, so a photo frame stops showing the
  /// track.
  ///
  /// api: DELETE /api/v1/music/now-playing
  static Future<void> clearNowPlaying() async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.replace(path: '$apiBasePath/music/now-playing'),
    );
    if (response.statusCode != 204 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'clear now playing');
    }
  }

  /// Lists the signed-in user's own `.m3u8` music playlists.
  ///
  /// api: GET /api/v1/music/playlists
  static Future<List<MusicPlaylistSummary>> listPlaylists() async {
    final json = await _get(
      '$apiBasePath/music/playlists',
      const {},
      'list playlists',
    );
    return [
      for (final item in _list(json['playlists']))
        MusicPlaylistSummary.fromJson(item),
    ];
  }

  /// Fetches one of the signed-in user's playlists and its ordered tracks.
  ///
  /// api: GET /api/v1/music/playlists/{name}
  static Future<MusicPlaylist> getPlaylist(String name) async {
    final response = await instance.authenticatedGet(_playlistUri(name));
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load playlist');
    }
    return MusicPlaylist.fromJson(_decodeMap(response.body));
  }

  /// Creates a new `.m3u8` playlist owned by the signed-in user.
  ///
  /// api: POST /api/v1/music/playlists
  static Future<MusicPlaylist> createPlaylist(
    String name, {
    List<MusicPlaylistTrackRef>? tracks,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.replace(path: '$apiBasePath/music/playlists'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'name': name,
        if (tracks != null)
          'tracks': [
            for (final t in tracks) {'serial': t.serial, 'relPath': t.relPath},
          ],
      }),
    );
    if (response.statusCode != 201 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'create playlist');
    }
    return MusicPlaylist.fromJson(_decodeMap(response.body));
  }

  /// Renames one of the signed-in user's playlists and/or replaces its ordered
  /// tracks (used for drag-to-reorder and track removal).
  ///
  /// api: PUT /api/v1/music/playlists/{name}
  static Future<MusicPlaylist> updatePlaylist(
    String name, {
    String? newName,
    List<MusicPlaylistTrackRef>? tracks,
  }) async {
    final response = await instance.authenticatedPut(
      _playlistUri(name),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'newName': ?newName,
        if (tracks != null)
          'tracks': [
            for (final t in tracks) {'serial': t.serial, 'relPath': t.relPath},
          ],
      }),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'update playlist');
    }
    return MusicPlaylist.fromJson(_decodeMap(response.body));
  }

  /// Appends [tracks] to the end of one of the signed-in user's playlists.
  ///
  /// api: POST /api/v1/music/playlists/{name}/tracks
  static Future<MusicPlaylist> addTracksToPlaylist(
    String name,
    List<MusicPlaylistTrackRef> tracks,
  ) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.replace(
        pathSegments: [
          ...apiBasePathSegments,
          'music',
          'playlists',
          name,
          'tracks',
        ],
      ),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'tracks': [
          for (final t in tracks) {'serial': t.serial, 'relPath': t.relPath},
        ],
      }),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'add tracks to playlist');
    }
    return MusicPlaylist.fromJson(_decodeMap(response.body));
  }

  /// Deletes one of the signed-in user's `.m3u8` playlists without touching
  /// any audio files.
  ///
  /// api: DELETE /api/v1/music/playlists/{name}
  static Future<void> deletePlaylist(String name) async {
    final response = await instance.authenticatedDelete(_playlistUri(name));
    if (response.statusCode != 204 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'delete playlist');
    }
  }

  /// Downloads one of the signed-in user's playlists serialized in [format]
  /// (`m3u8`, `m3u`, `pls`, or `xspf`).
  ///
  /// api: GET /api/v1/music/playlists/{name}/export
  static Future<Uint8List> exportPlaylist(
    String name, {
    PlaylistExportFormat format = PlaylistExportFormat.m3u8,
  }) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        pathSegments: [
          ...apiBasePathSegments,
          'music',
          'playlists',
          name,
          'export',
        ],
        queryParameters: {'format': format.id},
      ),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'export playlist');
    }
    return response.bodyBytes;
  }

  /// Imports an M3U, M3U8, PLS, or XSPF playlist file, matches its songs
  /// against the signed-in user's readable library, saves it as `.m3u8`, and
  /// returns match counts and any unmatched tracks.
  ///
  /// api: POST /api/v1/music/playlists/import
  static Future<PlaylistImportResult> importPlaylist(
    Uint8List bytes, {
    String? name,
    String? filename,
    String? format,
    bool keepMissing = true,
  }) async {
    final query = <String, String>{
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      if (filename != null && filename.trim().isNotEmpty)
        'filename': filename.trim(),
      if (format != null && format.trim().isNotEmpty) 'format': format.trim(),
      'keepMissing': '$keepMissing',
    };
    final response = await instance.authenticatedPost(
      apiBaseUri.replace(
        path: '$apiBasePath/music/playlists/import',
        queryParameters: query,
      ),
      headers: const {'Content-Type': 'text/plain; charset=utf-8'},
      body: bytes,
    );
    if (response.statusCode != 201 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'import playlist');
    }
    return PlaylistImportResult.fromJson(_decodeMap(response.body));
  }

  /// The playlist called [name]; its callers name the endpoint.
  ///
  /// api: none
  static Uri _playlistUri(String name) => apiBaseUri.replace(
    pathSegments: [...apiBasePathSegments, 'music', 'playlists', name],
  );

  /// The smart playlist called [name]; its callers name the endpoint.
  ///
  /// api: none
  static Uri _smartPlaylistUri(String name) => apiBaseUri.replace(
    pathSegments: [...apiBasePathSegments, 'music', 'smart-playlists', name],
  );

  /// Creates a new `.nsp` smart playlist owned by the signed-in user and
  /// returns its evaluated first page (#3001).
  ///
  /// api: POST /api/v1/music/smart-playlists
  static Future<SmartPlaylistDetail> createSmartPlaylist(
    String name,
    SmartPlaylistSpec spec,
  ) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.replace(path: '$apiBasePath/music/smart-playlists'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name, 'spec': spec.toJson()}),
    );
    if (response.statusCode != 201 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'create smart playlist');
    }
    return SmartPlaylistDetail.fromJson(_decodeMap(response.body));
  }

  /// Evaluates one paginated slice of a smart playlist on the server (#3001).
  ///
  /// api: GET /api/v1/music/smart-playlists/{name}
  static Future<SmartPlaylistDetail> getSmartPlaylist(
    String name, {
    int offset = 0,
    int limit = 100,
    int? seed,
  }) async {
    final response = await instance.authenticatedGet(
      _smartPlaylistUri(name).replace(
        queryParameters: {
          'offset': '$offset',
          'limit': '$limit',
          if (seed != null && seed != 0) 'seed': '$seed',
        },
      ),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load smart playlist');
    }
    return SmartPlaylistDetail.fromJson(_decodeMap(response.body));
  }

  /// Renames and/or updates the rules of a smart playlist (#3001).
  ///
  /// api: PUT /api/v1/music/smart-playlists/{name}
  static Future<SmartPlaylistDetail> updateSmartPlaylist(
    String name, {
    String? newName,
    SmartPlaylistSpec? spec,
  }) async {
    final response = await instance.authenticatedPut(
      _smartPlaylistUri(name),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'newName': ?newName,
        if (spec != null) 'spec': spec.toJson(),
      }),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'update smart playlist');
    }
    return SmartPlaylistDetail.fromJson(_decodeMap(response.body));
  }

  /// Deletes one of the signed-in user's `.nsp` smart playlists without
  /// touching any audio files (#3001).
  ///
  /// api: DELETE /api/v1/music/smart-playlists/{name}
  static Future<void> deleteSmartPlaylist(String name) async {
    final response = await instance.authenticatedDelete(
      _smartPlaylistUri(name),
    );
    if (response.statusCode != 204 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'delete smart playlist');
    }
  }

  /// Previews unsaved smart playlist rules and returns the bounded match count
  /// plus sample tracks (#3001).
  ///
  /// api: POST /api/v1/music/smart-playlists/preview
  static Future<SmartPlaylistPreview> previewSmartPlaylist(
    SmartPlaylistSpec spec, {
    int limit = 10,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.replace(path: '$apiBasePath/music/smart-playlists/preview'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'spec': spec.toJson(), 'limit': limit}),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'preview smart playlist');
    }
    return SmartPlaylistPreview.fromJson(_decodeMap(response.body));
  }

  /// Materializes the current matches of smart playlist [name] into a static
  /// `.m3u8` playlist named [targetName] (#3001).
  ///
  /// api: POST /api/v1/music/smart-playlists/{name}/snapshot
  static Future<MusicPlaylist> snapshotSmartPlaylist(
    String name, {
    required String targetName,
    int? seed,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.replace(
        pathSegments: [
          ...apiBasePathSegments,
          'music',
          'smart-playlists',
          name,
          'snapshot',
        ],
      ),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'targetName': targetName,
        if (seed != null && seed != 0) 'seed': seed,
      }),
    );
    if (response.statusCode != 201 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'save playlist snapshot');
    }
    return MusicPlaylist.fromJson(_decodeMap(response.body));
  }

  /// Sets or clears the signed-in user's 1..5 star rating and/or favorite flag
  /// on one readable track (#3001).
  ///
  /// api: PUT /api/v1/music/tracks/rating
  static Future<TrackRatingState> setTrackRating({
    required String relPath,
    String serial = '',
    int? rating,
    bool? loved,
  }) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.replace(path: '$apiBasePath/music/tracks/rating'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'serial': serial,
        'relPath': relPath,
        'rating': ?rating,
        'loved': ?loved,
      }),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'update track rating');
    }
    return TrackRatingState.fromJson(_decodeMap(response.body));
  }

  static Map<String, dynamic> _decodeMap(String body) {
    final decoded = jsonDecode(body);
    return decoded is Map<String, dynamic> ? decoded : const {};
  }

  /// GETs every page of the listing at [path], reading each page's [key]
  /// until `total` is reached.
  ///
  /// ponytail: holds the whole listing in memory; page lazily as the list
  /// scrolls if libraries outgrow that.
  ///
  /// api: none
  static Future<List<Map<String, dynamic>>> _pages(
    String path,
    String key,
    Map<String, String> query,
    String context,
  ) async {
    final items = <Map<String, dynamic>>[];
    while (true) {
      final json = await _get(path, {
        ...query,
        'offset': '${items.length}',
        'limit': '$_pageSize',
      }, context);
      final page = _list(json[key]).toList();
      items.addAll(page);
      final total = (json['total'] as num?)?.toInt() ?? 0;
      if (page.isEmpty || items.length >= total) return items;
    }
  }

  /// GETs [path] with [query] and reads the JSON object it answers.
  ///
  /// api: none
  static Future<Map<String, dynamic>> _get(
    String path,
    Map<String, String> query,
    String context,
  ) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: path,
        queryParameters: query.isEmpty ? null : query,
      ),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, context);
    }
    final decoded = jsonDecode(response.body);
    return decoded is Map<String, dynamic> ? decoded : const {};
  }

  static Iterable<Map<String, dynamic>> _list(Object? value) =>
      (value is List ? value : const <Object?>[])
          .whereType<Map<String, dynamic>>();
}
