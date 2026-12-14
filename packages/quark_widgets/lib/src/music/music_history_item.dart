import 'package:flutter/foundation.dart';

import 'music_track_item.dart';

/// Immutable play-history summary for one song in a history strip.
@immutable
class MusicHistoryItem {
  /// Creates a play-history entry for [track] with [playCount] recorded plays.
  const MusicHistoryItem({required this.track, required this.playCount});

  /// The played track metadata.
  final MusicTrackItem track;

  /// How many times the signed-in user has played [track].
  final int playCount;

  /// Stable identifier combining device serial and path, used for widget keys.
  String get id =>
      track.serial.isEmpty ? track.path : '${track.serial}:${track.path}';
}
