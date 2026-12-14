import 'package:flutter/foundation.dart';

/// One subtitle track a viewer can pick, as a subtitle picker lists it.
@immutable
class SubtitleTrackOption {
  /// Creates a track option named [label].
  const SubtitleTrackOption({
    required this.id,
    required this.label,
    this.detail,
  });

  /// Identifies the track to the caller, and builds its row's key.
  final String id;

  /// What the picker shows, such as "English".
  final String label;

  /// A second line telling apart tracks of one language, such as
  /// "Forced · Movie.forced.en.srt". Null shows none.
  final String? detail;

  @override
  bool operator ==(Object other) =>
      other is SubtitleTrackOption &&
      other.id == id &&
      other.label == label &&
      other.detail == detail;

  @override
  int get hashCode => Object.hash(id, label, detail);
}
