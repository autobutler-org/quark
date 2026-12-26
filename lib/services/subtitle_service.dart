import 'dart:convert';

import 'package:quark/models/subtitle_preferences.dart';
import 'package:quark/models/subtitle_track.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/subtitle_parser.dart';
import 'package:quark_widgets/quark_widgets.dart' show SubtitleCue;

/// The subtitle files beside a video (`/api/v1/playback/subtitles`), and the
/// subtitle choices kept in the account's settings. A video and a track are
/// addressed by files-relative path and device serial, where a null or empty
/// serial is the internal drive.
///
/// A refusal throws [ApiException]; the status code is what [Errors] reads.
class SubtitleService with AuthenticatedService {
  SubtitleService._();

  /// The one instance, which carries the session.
  static final SubtitleService instance = SubtitleService._();

  static const _path = '$apiBasePath/playback/subtitles';

  /// The largest subtitle file the player reads, in bytes. A subtitle file is
  /// a few hundred kilobytes; one past this is not worth holding in memory.
  static const maxBytes = 8 << 20;

  /// The subtitle files beside the video at [relPath] that the user can read,
  /// followed by any subtitle tracks stored inside the video.
  ///
  /// api: GET /api/v1/playback/subtitles
  static Future<List<SubtitleTrack>> list(
    String relPath, {
    String? serial,
  }) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: _path,
        queryParameters: {'relPath': relPath, 'deviceSerial': serial ?? ''},
      ),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to list subtitles');
    }
    return (jsonDecode(response.body) as List<dynamic>)
        .whereType<Map<String, dynamic>>()
        .map(SubtitleTrack.fromJson)
        .toList(growable: false);
  }

  /// The cues of [track], read from the Quark and parsed here. Sidecar files
  /// larger than [maxBytes] are refused before they are fetched; embedded text
  /// tracks are extracted as WebVTT on the server.
  ///
  /// api: GET /api/v1/playback/subtitles/file
  static Future<List<SubtitleCue>> fetchCues(
    SubtitleTrack track, {
    String? serial,
  }) async {
    if (!track.embedded && track.size > maxBytes) {
      throw const MessageException(Errors.subtitleTooLarge);
    }
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: '$_path/file',
        queryParameters: {
          'relPath': track.relPath,
          'deviceSerial': serial ?? '',
          if (track.embedded && track.track != null) 'track': '${track.track}',
        },
      ),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load subtitles');
    }
    return parseSubtitles(
      decodeSubtitleBytes(response.bodyBytes),
      track.embedded ? 'vtt' : track.format,
    );
  }

  /// The user's subtitle choices; the defaults when they never chose.
  ///
  /// api: GET /api/v1/settings/me
  static Future<SubtitlePreferences> loadPreferences() async =>
      SubtitlePreferences.fromJson(
        (await SettingsService.getMySettings())['subtitles'],
      );

  /// Stores the user's subtitle choices, keeping every other setting.
  ///
  /// api: GET /api/v1/settings/me
  /// api: PUT /api/v1/settings/me
  static Future<void> savePreferences(SubtitlePreferences preferences) =>
      SettingsService.updateMySettings(
        (current) => {...current, 'subtitles': preferences.toJson()},
      );
}
