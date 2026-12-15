/// A track's lyrics as `GET /api/v0/music/lyrics` answers them: read from the
/// Quark's own files (a `.lrc` or `.txt` beside the track, or its tags), never
/// looked up online.
class MusicLyrics {
  const MusicLyrics({
    required this.source,
    required this.synced,
    required this.lines,
  });

  /// Reads the `lyrics` object of `GET /api/v0/music/lyrics`.
  factory MusicLyrics.fromJson(Map<String, dynamic> json) => MusicLyrics(
    source: json['source']?.toString() ?? '',
    synced: json['synced'] == true,
    lines: [
      for (final line
          in (json['lines'] is List ? json['lines'] as List : const [])
              .whereType<Map<String, dynamic>>())
        (
          time: Duration(milliseconds: (line['timeMs'] as num?)?.toInt() ?? 0),
          text: line['text']?.toString() ?? '',
        ),
    ],
  );

  /// Where they came from: `lrc`, `embedded` or `txt`.
  final String source;

  /// Whether every line carries the time it is sung at.
  final bool synced;

  /// The lines, in time order when [synced]; each time is zero otherwise.
  final List<({Duration time, String text})> lines;
}
