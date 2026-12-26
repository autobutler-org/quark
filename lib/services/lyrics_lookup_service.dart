import 'dart:convert';

import 'package:quark/models/lyrics_lookup.dart';
import 'package:quark/models/music_lyrics.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The online lyrics lookup API under `/api/v1/music/lyrics/lookup`: the
/// household's switch, looking one song up, and saving what was found.
///
/// The app never contacts the lyrics service itself. The Quark does, and
/// only when [lookup] is called for a song a person asked about.
class LyricsLookupService with AuthenticatedService {
  LyricsLookupService._();
  static final LyricsLookupService instance = LyricsLookupService._();

  static const _base = '$apiBasePath/music/lyrics/lookup';

  /// The household's switch and the service a lookup would ask.
  ///
  /// api: GET /api/v1/music/lyrics/lookup/settings
  static Future<LyricsLookupSettings> getSettings() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(path: '$_base/settings'),
    );
    return LyricsLookupSettings.fromJson(
      _decode(response.statusCode, response.body, 'read lyrics lookup'),
    );
  }

  /// Turns the lookup on or off for the household. Admins only.
  ///
  /// api: PUT /api/v1/music/lyrics/lookup/settings
  static Future<LyricsLookupSettings> setEnabled(bool enabled) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.replace(path: '$_base/settings'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'enabled': enabled}),
    );
    return LyricsLookupSettings.fromJson(
      _decode(response.statusCode, response.body, 'save lyrics lookup'),
    );
  }

  /// Asks the Quark to look up the lyrics of the audio file at [relPath] on
  /// the drive [serial] (empty for the internal one). The Quark sends on only
  /// [title], [artist], [album] and [length], never the path.
  ///
  /// api: POST /api/v1/music/lyrics/lookup
  static Future<LyricsLookupResult> lookup({
    required String relPath,
    required String title,
    required String artist,
    String serial = '',
    String album = '',
    Duration length = Duration.zero,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.replace(path: _base),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'serial': serial,
        'relPath': relPath,
        'title': title,
        'artist': artist,
        'album': album,
        'durationSeconds': length.inMilliseconds / 1000,
      }),
    );
    return LyricsLookupResult.fromJson(
      _decode(response.statusCode, response.body, 'look up lyrics'),
    );
  }

  /// Saves the lyrics the last [lookup] found for the audio file at
  /// [relPath] in a lyrics file beside it, and returns them as the track's
  /// lyrics.
  ///
  /// api: POST /api/v1/music/lyrics/lookup/save
  static Future<MusicLyrics> save({
    required String relPath,
    String serial = '',
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.replace(path: '$_base/save'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'serial': serial, 'relPath': relPath}),
    );
    return MusicLyrics.fromResponse(
      _decode(response.statusCode, response.body, 'save looked-up lyrics'),
    );
  }

  static Map<String, dynamic> _decode(int status, String body, String context) {
    if (status != 200) throw ApiException(status, context);
    final decoded = jsonDecode(body);
    return decoded is Map<String, dynamic> ? decoded : const {};
  }
}
