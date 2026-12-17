// cspell:ignore vobsub dvbsub webvtt

import 'package:quark/utils/subtitle_language.dart';
import 'package:quark_widgets/quark_widgets.dart' show SubtitleTrackOption;

/// A subtitle track for a video — either a subtitle file beside it or a track
/// stored inside the video file — as `GET /api/v0/playback/subtitles` lists it.
class SubtitleTrack {
  /// Creates a track for the file or embedded video track at [relPath].
  const SubtitleTrack({
    required this.relPath,
    required this.name,
    required this.format,
    this.language,
    this.isDefault = false,
    this.forced = false,
    this.hearingImpaired = false,
    this.label,
    this.size = 0,
    this.embedded = false,
    this.track,
    this.codec,
    this.unavailable = false,
  });

  /// The subtitle file's files-relative path for a sidecar, or the video's
  /// files-relative path for an embedded track, on the video's device.
  final String relPath;

  /// The file's name for a sidecar; empty for an embedded track.
  final String name;

  /// srt, vtt, ass or ssa for a sidecar, vtt for an extractable embedded
  /// track, or empty for an unavailable embedded track.
  final String format;

  /// The lowercase language tag ("en", "pt-br"); null when unknown.
  final String? language;

  /// Whether the container marked this embedded track as the default track.
  final bool isDefault;

  /// Whether the track is only the foreign-language lines.
  final bool forced;

  /// Whether the track also describes sounds (SDH).
  final bool hearingImpaired;

  /// What else the file name says ("Commentary"), or the embedded track's
  /// title; null when nothing.
  final String? label;

  /// The file's size in bytes for a sidecar, or 0 for an embedded track.
  final int size;

  /// Whether this track is stored inside the video file rather than beside it.
  final bool embedded;

  /// 1-based embedded subtitle track index inside the video; null for a
  /// sidecar file.
  final int? track;

  /// Normalized subtitle codec for an embedded track ("srt", "ass", "webvtt",
  /// "mov_text", "pgs", "vobsub"); null for a sidecar file.
  final String? codec;

  /// Whether this embedded track cannot be extracted and shown as text (for
  /// example, image-based PGS or VobSub tracks).
  final bool unavailable;

  /// Whether this track can be turned on in the player.
  bool get isAvailable => !unavailable;

  /// Stable identifier across sidecar and embedded tracks: [relPath] for a
  /// sidecar file, or `relPath#track` for an embedded track.
  String get id => embedded && track != null ? '$relPath#$track' : relPath;

  /// The language this track counts as when the choice is remembered:
  /// [language], or `und` for a track whose language is unknown.
  String get preferenceLanguage => language ?? untaggedSubtitleLanguage;

  /// Parses one entry of the listing.
  factory SubtitleTrack.fromJson(Map<String, dynamic> json) {
    String? nonEmpty(Object? value) =>
        value is String && value.isNotEmpty ? value : null;
    final rawTrack = (json['track'] as num?)?.toInt();
    return SubtitleTrack(
      relPath: json['relPath'] as String? ?? '',
      name: json['name'] as String? ?? '',
      format: json['format'] as String? ?? '',
      language: nonEmpty(json['language']),
      isDefault: json['default'] == true,
      forced: json['forced'] == true,
      hearingImpaired: json['hearingImpaired'] == true,
      label: nonEmpty(json['label']),
      size: (json['size'] as num?)?.toInt() ?? 0,
      embedded: json['embedded'] == true,
      track: rawTrack != null && rawTrack > 0 ? rawTrack : null,
      codec: nonEmpty(json['codec']),
      unavailable: json['unavailable'] == true,
    );
  }

  /// Plain-wording explanation for an embedded track that cannot be shown as
  /// text, written without technical acronyms.
  static String _unavailableReason(String? codec) => switch (codec) {
    'pgs' ||
    'vobsub' ||
    'dvbsub' => "Not available — stored as pictures and can't be shown here.",
    _ => "Not available — this subtitle format can't be shown here.",
  };

  /// The row a subtitle picker shows: the language's name, then the flags,
  /// the label and either the file name or "In video" on the second line, so
  /// two tracks in the same language can be told apart.
  SubtitleTrackOption toOption() {
    final language = this.language;
    final detailParts = [
      if (forced) 'Forced',
      if (hearingImpaired) 'SDH',
      ?label,
      if (embedded) 'In video' else if (name.isNotEmpty) name,
    ];
    return SubtitleTrackOption(
      id: id,
      label: language == null ? 'Unknown language' : languageName(language),
      detail: detailParts.isEmpty ? null : detailParts.join(' · '),
      unavailableReason: unavailable ? _unavailableReason(codec) : null,
    );
  }
}
