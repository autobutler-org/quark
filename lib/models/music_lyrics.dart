/// A track's lyrics as `GET /api/v1/music/lyrics` answers them: read from the
/// Quark's own files (a `.lrc` or `.txt` beside the track, or its tags), never
/// looked up online.
class MusicLyrics {
  const MusicLyrics({
    required this.source,
    required this.synced,
    required this.lines,
    this.editable = false,
    this.canEmbed = false,
  });

  /// Reads the full `GET /api/v1/music/lyrics` response (`lyrics`, `editable`,
  /// `canEmbed`). When the track has no lyrics, [source] is empty, [synced] is
  /// false, and [lines] is empty, while [editable] and [canEmbed] still reflect
  /// the caller's permissions on the track.
  factory MusicLyrics.fromResponse(Map<String, dynamic> json) {
    final editable = json['editable'] == true;
    final canEmbed = json['canEmbed'] == true;
    final lyrics = json['lyrics'];
    if (lyrics is Map<String, dynamic>) {
      return MusicLyrics.fromJson(
        lyrics,
        editable: editable,
        canEmbed: canEmbed,
      );
    }
    return MusicLyrics(
      source: '',
      synced: false,
      lines: const [],
      editable: editable,
      canEmbed: canEmbed,
    );
  }

  /// Reads the `lyrics` object of `GET /api/v1/music/lyrics`.
  factory MusicLyrics.fromJson(
    Map<String, dynamic> json, {
    bool editable = false,
    bool canEmbed = false,
  }) => MusicLyrics(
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
    editable: editable,
    canEmbed: canEmbed,
  );

  /// Where they came from: `lrc`, `embedded`, `txt`, or empty when the track
  /// has no lyrics.
  final String source;

  /// Whether every line carries the time it is sung at.
  final bool synced;

  /// The lines, in time order when [synced]; each time is zero otherwise.
  final List<({Duration time, String text})> lines;

  /// Whether the signed-in account has write access to edit lyrics for this
  /// track.
  final bool editable;

  /// Whether the track's format supports writing embedded lyrics tags and the
  /// caller has write access.
  final bool canEmbed;

  /// Whether the track carries any lyrics lines.
  bool get hasLyrics => lines.isNotEmpty;
}
