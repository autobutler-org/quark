import 'package:flutter/foundation.dart';

/// One category of content a video conversion cannot carry into the chosen
/// format, displayed inside `TranscodeDropWarning`.
@immutable
class TranscodeDropItem {
  /// Creates a dropped-content entry with its machine [kind], plain-language
  /// [summary], optional item [count], and optional track [labels].
  const TranscodeDropItem({
    required this.kind,
    required this.summary,
    this.count = 0,
    this.labels = const [],
  });

  /// Stable category identifier (`subtitles`, `chapters`, `timecode`,
  /// `rotation`, `metadata`, `audio_tracks`, or `video_tracks`).
  final String kind;

  /// Plain, non-technical phrase describing what is dropped (for example,
  /// `2 subtitle tracks` or `chapters`).
  final String summary;

  /// Number of items in this category when counted, or `0`.
  final int count;

  /// Optional track names or languages (for example, `['English', 'Spanish']`).
  final List<String> labels;
}
