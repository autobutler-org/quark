import 'package:flutter/foundation.dart';

/// One timed line of a subtitle track: [text] shows from [start] until just
/// before [end].
@immutable
class SubtitleCue {
  /// Creates a cue shown from [start] to [end].
  const SubtitleCue({
    required this.start,
    required this.end,
    required this.text,
  });

  /// When the cue appears.
  final Duration start;

  /// When the cue goes away. A cue is not shown at [end] itself.
  final Duration end;

  /// The plain text to show; lines are separated by `\n`.
  final String text;

  /// Whether the cue is on screen at [position].
  bool isActiveAt(Duration position) => position >= start && position < end;

  @override
  bool operator ==(Object other) =>
      other is SubtitleCue &&
      other.start == start &&
      other.end == end &&
      other.text == text;

  @override
  int get hashCode => Object.hash(start, end, text);

  @override
  String toString() => 'SubtitleCue($start, $end, $text)';
}
