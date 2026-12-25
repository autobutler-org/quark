import 'package:flutter/foundation.dart';

/// One quick time choice offered by `QuarkChatScheduleSheet` (#5499, #5500).
@immutable
class ChatSchedulePreset {
  /// Creates a schedule preset.
  const ChatSchedulePreset({
    required this.id,
    required this.label,
    required this.at,
    this.timeLabel = '',
  });

  /// Stable identifier used for `ValueKey('chat_schedule_preset_$id')`.
  final String id;

  /// Plain-language household label (for example `"In 1 hour"` or
  /// `"Tonight at 20:00"`).
  final String label;

  /// Short formatted target time or day shown beside [label] (for example
  /// `"15:30"` or `"Tomorrow"`).
  final String timeLabel;

  /// Target local or UTC timestamp selected when this preset is tapped.
  final DateTime at;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatSchedulePreset &&
          other.id == id &&
          other.label == label &&
          other.timeLabel == timeLabel &&
          other.at == at;

  @override
  int get hashCode => Object.hash(id, label, timeLabel, at);
}
