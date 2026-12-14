import 'package:quark/utils/subtitle_language.dart';
import 'package:quark_widgets/quark_widgets.dart' show SubtitleTrackOption;

/// A subtitle file beside a video, as `GET /api/v0/playback/subtitles` lists
/// it.
class SubtitleTrack {
  /// Creates a track for the file at [relPath].
  const SubtitleTrack({
    required this.relPath,
    required this.name,
    required this.format,
    this.language,
    this.forced = false,
    this.hearingImpaired = false,
    this.label,
    this.size = 0,
  });

  /// The subtitle file's files-relative path, on the video's device.
  final String relPath;

  /// The file's name.
  final String name;

  /// srt, vtt, ass or ssa.
  final String format;

  /// The lowercase language tag its name carries ("en", "pt-br"); null when
  /// it carries none.
  final String? language;

  /// Whether the track is only the foreign-language lines.
  final bool forced;

  /// Whether the track also describes sounds (SDH).
  final bool hearingImpaired;

  /// What else the file name says, such as "Commentary"; null when nothing.
  final String? label;

  /// The file's size in bytes.
  final int size;

  /// The language this track counts as when the choice is remembered:
  /// [language], or `und` for a track whose name carries none.
  String get preferenceLanguage => language ?? untaggedSubtitleLanguage;

  /// Parses one entry of the listing.
  factory SubtitleTrack.fromJson(Map<String, dynamic> json) {
    String? nonEmpty(Object? value) =>
        value is String && value.isNotEmpty ? value : null;
    return SubtitleTrack(
      relPath: json['relPath'] as String? ?? '',
      name: json['name'] as String? ?? '',
      format: json['format'] as String? ?? '',
      language: nonEmpty(json['language']),
      forced: json['forced'] == true,
      hearingImpaired: json['hearingImpaired'] == true,
      label: nonEmpty(json['label']),
      size: (json['size'] as num?)?.toInt() ?? 0,
    );
  }

  /// The row a subtitle picker shows: the language's name, then the flags,
  /// the label and the file name on the second line, so two English tracks
  /// can be told apart.
  SubtitleTrackOption toOption() {
    final language = this.language;
    return SubtitleTrackOption(
      id: relPath,
      label: language == null ? 'Unknown language' : languageName(language),
      detail: [
        if (forced) 'Forced',
        if (hearingImpaired) 'SDH',
        ?label,
        name,
      ].join(' · '),
    );
  }
}
