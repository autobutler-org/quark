/// The household's switch for looking up lyrics online, as
/// `GET /api/v0/music/lyrics/lookup/settings` answers it: off until an admin
/// turns it on, with the one service a lookup would ask.
class LyricsLookupSettings {
  const LyricsLookupSettings({
    this.enabled = false,
    this.service = '',
    this.host = '',
  });

  /// Reads the settings response.
  factory LyricsLookupSettings.fromJson(Map<String, dynamic> json) =>
      LyricsLookupSettings(
        enabled: json['enabled'] == true,
        service: json['service']?.toString() ?? '',
        host: json['host']?.toString() ?? '',
      );

  /// Whether a person may look lyrics up online.
  final bool enabled;

  /// The lyrics service's name, such as `LRCLIB`.
  final String service;

  /// The lyrics service's address, such as `lrclib.net`.
  final String host;
}

/// How a lookup ended.
enum LyricsLookupOutcome {
  /// The service had lyrics.
  found,

  /// The service had none.
  notFound,

  /// The service lists the song as having no words.
  instrumental,
}

/// What `POST /api/v0/music/lyrics/lookup` found for one song.
class LyricsLookupResult {
  const LyricsLookupResult({
    required this.outcome,
    this.synced = false,
    this.lines = const [],
  });

  /// Reads the lookup response. A status this build does not know, or
  /// `found` with no lines, reads as not found.
  factory LyricsLookupResult.fromJson(Map<String, dynamic> json) {
    final lines = [
      for (final line
          in (json['lines'] is List ? json['lines'] as List : const [])
              .whereType<Map<String, dynamic>>())
        (
          time: Duration(milliseconds: (line['timeMs'] as num?)?.toInt() ?? 0),
          text: line['text']?.toString() ?? '',
        ),
    ];
    return LyricsLookupResult(
      outcome: switch (json['status']) {
        'found' when lines.isNotEmpty => LyricsLookupOutcome.found,
        'instrumental' => LyricsLookupOutcome.instrumental,
        _ => LyricsLookupOutcome.notFound,
      },
      synced: json['synced'] == true,
      lines: lines,
    );
  }

  /// How the lookup ended.
  final LyricsLookupOutcome outcome;

  /// Whether every line carries the time it is sung at.
  final bool synced;

  /// The lyrics, empty unless [outcome] is [LyricsLookupOutcome.found].
  final List<({Duration time, String text})> lines;
}
