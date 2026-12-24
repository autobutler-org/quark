import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What the Quark reports for `GET /api/v0/videos/edit` (#4210).
@immutable
class VideoEditState {
  /// Creates a video edit state snapshot.
  const VideoEditState({
    this.hasOriginal = false,
    this.hasEdits = false,
    this.canBakeRotation = false,
    this.rotation = 0,
    this.edits = VideoPlaybackEdits.none,
  });

  /// Default state for an unedited video before metadata arrives.
  static const VideoEditState empty = VideoEditState();

  /// Whether the untouched original bytes are kept in `.quark-originals`.
  final bool hasOriginal;

  /// Whether the video has either a kept original or saved playback edits.
  final bool hasEdits;

  /// Whether quarter-turn rotation bakes into the file's display matrix.
  final bool canBakeRotation;

  /// Current baked rotation reported by the container (counterclockwise deg).
  final int rotation;

  /// Saved non-destructive playback instructions (crop, flip, color, or
  /// non-ISOBMFF rotation).
  final VideoPlaybackEdits edits;

  /// Parses the JSON returned by `GET /api/v0/videos/edit`.
  factory VideoEditState.fromJson(Map<String, dynamic> json) => VideoEditState(
    hasOriginal: json['hasOriginal'] == true,
    hasEdits: json['hasEdits'] == true,
    canBakeRotation: json['canBakeRotation'] == true,
    rotation: (json['rotation'] as num?)?.toInt() ?? 0,
    edits: VideoPlaybackEdits.fromJson(json['edits']),
  );

  /// Returns a copy with updated fields.
  VideoEditState copyWith({
    bool? hasOriginal,
    bool? hasEdits,
    bool? canBakeRotation,
    int? rotation,
    VideoPlaybackEdits? edits,
  }) => VideoEditState(
    hasOriginal: hasOriginal ?? this.hasOriginal,
    hasEdits: hasEdits ?? this.hasEdits,
    canBakeRotation: canBakeRotation ?? this.canBakeRotation,
    rotation: rotation ?? this.rotation,
    edits: edits ?? this.edits,
  );
}
