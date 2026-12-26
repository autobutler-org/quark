import 'package:flutter/foundation.dart';

/// One category of content that converting a video into a target format will
/// not carry across, as reported in `GET /api/v1/videos/transcode/formats`.
@immutable
class TranscodeDrop {
  const TranscodeDrop({
    required this.kind,
    required this.summary,
    this.count = 0,
    this.labels = const [],
  });

  /// Stable category identifier (`subtitles`, `chapters`, `timecode`,
  /// `rotation`, `metadata`, `audio_tracks`, or `video_tracks`).
  final String kind;

  /// Plain, non-technical phrase describing what is dropped.
  final String summary;

  /// Number of items dropped in this category when counted, or `0`.
  final int count;

  /// Optional track names or languages, when known.
  final List<String> labels;

  factory TranscodeDrop.fromJson(Map<String, dynamic> json) => TranscodeDrop(
    kind: json['kind'] as String? ?? '',
    summary: json['summary'] as String? ?? '',
    count: (json['count'] as num?)?.toInt() ?? 0,
    labels: (json['labels'] as List? ?? const [])
        .whereType<String>()
        .where((label) => label.isNotEmpty)
        .toList(),
  );
}

/// A video format the Quark can convert to, as
/// `GET /api/v1/videos/transcode/formats` lists it.
@immutable
class TranscodeFormat {
  const TranscodeFormat({
    required this.format,
    required this.label,
    this.drops = const [],
    this.keeps = const [],
    this.dropWarning,
    this.keptSummary,
  });

  /// The value `transcodeVideo` takes: the file extension without the dot.
  final String format;

  /// Its display name, such as "MOV" or "WebM".
  final String label;

  /// Categories of content that converting into this format will drop.
  final List<TranscodeDrop> drops;

  /// Parts of the video that survive the conversion (such as `video`, `audio`,
  /// or `rotation`).
  final List<String> keeps;

  /// Plain-language sentence naming what this conversion won't keep, or null.
  final String? dropWarning;

  /// Plain-language sentence naming what this conversion keeps, or null.
  final String? keptSummary;

  factory TranscodeFormat.fromJson(Map<String, dynamic> json) {
    final rawWarning = json['dropWarning'] as String?;
    final rawKept = json['keptSummary'] as String?;
    return TranscodeFormat(
      format: json['format'] as String? ?? '',
      label: json['label'] as String? ?? '',
      drops: (json['drops'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(TranscodeDrop.fromJson)
          .where((d) => d.kind.isNotEmpty && d.summary.isNotEmpty)
          .toList(),
      keeps: (json['keeps'] as List? ?? const [])
          .whereType<String>()
          .where((k) => k.isNotEmpty)
          .toList(),
      dropWarning: rawWarning == null || rawWarning.isEmpty ? null : rawWarning,
      keptSummary: rawKept == null || rawKept.isEmpty ? null : rawKept,
    );
  }

  /// The `formats` list of the endpoint's body, skipping any entry that is not
  /// an object or names no format.
  static List<TranscodeFormat> listFromJson(Map<String, dynamic> json) =>
      (json['formats'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(TranscodeFormat.fromJson)
          .where((f) => f.format.isNotEmpty)
          .toList();
}
