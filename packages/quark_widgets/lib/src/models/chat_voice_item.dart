import 'package:flutter/foundation.dart';

/// What makes an audio file in chat a voice message (#5837): how long it is
/// and how loud it was along the way.
@immutable
class ChatVoiceItem {
  /// Creates the description of a recording [duration] long.
  const ChatVoiceItem({required this.duration, this.levels = const []});

  /// What a voice message is called wherever a file would show its name.
  static const String label = 'Voice message';

  /// The most [levels] a message carries.
  static const int maxLevels = 64;

  /// How long the recording is.
  final Duration duration;

  /// The recording's waveform, in order, each level from 0 (silence) to 1.
  /// Empty when the recorder reported none.
  final List<double> levels;

  /// [d] as a clock reads: `0:42`, `12:05`, `1:02:09`.
  static String clock(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    final seconds = two(d.inSeconds % 60);
    return d.inHours > 0
        ? '${d.inHours}:${two(d.inMinutes % 60)}:$seconds'
        : '${d.inMinutes}:$seconds';
  }

  /// [d] in short, for the length of several together: `42 s`, `5 min`,
  /// `1 h 5 min`.
  static String brief(Duration d) {
    if (d.inMinutes == 0) return '${d.inSeconds} s';
    final minutes = d.inMinutes % 60;
    return [
      if (d.inHours > 0) '${d.inHours} h',
      if (minutes > 0) '$minutes min',
    ].join(' ');
  }

  /// [d] as a screen reader says it: `1 minute 5 seconds`.
  static String spoken(Duration d) {
    String unit(int n, String name) => '$n $name${n == 1 ? '' : 's'}';
    final seconds = unit(d.inSeconds % 60, 'second');
    return d.inMinutes == 0
        ? seconds
        : '${unit(d.inMinutes, 'minute')} $seconds';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatVoiceItem &&
          other.duration == duration &&
          listEquals(other.levels, levels);

  @override
  int get hashCode => Object.hash(duration, Object.hashAll(levels));
}
