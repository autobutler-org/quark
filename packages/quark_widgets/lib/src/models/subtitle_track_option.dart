import 'package:flutter/foundation.dart';

/// One subtitle track a viewer can pick, as a subtitle picker lists it.
@immutable
class SubtitleTrackOption {
  /// Creates a track option named [label].
  const SubtitleTrackOption({
    required this.id,
    required this.label,
    this.detail,
    this.unavailableReason,
  });

  /// Identifies the track to the caller, and builds its row's key.
  final String id;

  /// What the picker shows, such as "English".
  final String label;

  /// A second line telling apart tracks of one language, such as
  /// "Forced · Movie.forced.en.srt" or "In video". Null shows none.
  final String? detail;

  /// Plain explanation shown when this track cannot be turned on in the
  /// player (for example, picture-based subtitles). Null means the track can
  /// be picked.
  final String? unavailableReason;

  /// Whether the viewer can pick this track.
  bool get isAvailable => unavailableReason == null;

  @override
  bool operator ==(Object other) =>
      other is SubtitleTrackOption &&
      other.id == id &&
      other.label == label &&
      other.detail == detail &&
      other.unavailableReason == unavailableReason;

  @override
  int get hashCode => Object.hash(id, label, detail, unavailableReason);
}
