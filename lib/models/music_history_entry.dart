import 'package:quark/models/music_track.dart';

/// Sort order accepted by `GET /api/v0/music/history`.
enum MusicHistorySort {
  recent('recent'),
  most('most');

  const MusicHistorySort(this.param);

  /// Query string value sent to the server.
  final String param;
}

/// One song in the user's play history, paired with its play count and last
/// played timestamp from `GET /api/v0/music/history`.
class MusicHistoryEntry {
  const MusicHistoryEntry({
    required this.track,
    required this.playCount,
    this.lastPlayedAt,
  });

  /// Decodes one entry from `GET /api/v0/music/history`'s `tracks` array.
  factory MusicHistoryEntry.fromJson(Map<String, dynamic> json) =>
      MusicHistoryEntry(
        track: MusicTrack.fromJson(
          json['track'] is Map<String, dynamic>
              ? json['track'] as Map<String, dynamic>
              : const {},
        ),
        playCount: (json['playCount'] as num?)?.toInt() ?? 0,
        lastPlayedAt: DateTime.tryParse(json['lastPlayedAt']?.toString() ?? ''),
      );

  /// The played track's library metadata.
  final MusicTrack track;

  /// Number of times the signed-in user played [track].
  final int playCount;

  /// When [track] was most recently played, or null if missing.
  final DateTime? lastPlayedAt;
}
