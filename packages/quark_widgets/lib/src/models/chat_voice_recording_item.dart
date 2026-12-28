import 'package:flutter/foundation.dart';

/// A voice message being recorded, as `QuarkMessageComposer` shows it
/// (#5837).
@immutable
class ChatVoiceRecordingItem {
  /// Creates the state of a recording [elapsed] long.
  const ChatVoiceRecordingItem({
    this.elapsed = Duration.zero,
    this.level = 0,
    this.isBusy = false,
  });

  /// How long it has been recording.
  final Duration elapsed;

  /// How loud it is now, from 0 (silence) to 1.
  final double level;

  /// Whether the microphone is still starting, or the recording is being
  /// finished. Neither can be sent yet.
  final bool isBusy;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatVoiceRecordingItem &&
          other.elapsed == elapsed &&
          other.level == level &&
          other.isBusy == isBusy;

  @override
  int get hashCode => Object.hash(elapsed, level, isBusy);
}
