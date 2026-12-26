import 'package:quark/models/music_playlist.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Supported playlist export formats offered by Quark's export endpoint
/// (`GET /api/v1/music/playlists/{name}/export`).
enum PlaylistExportFormat {
  /// UTF-8 extended M3U (`.m3u8`), Quark's native format.
  m3u8('m3u8', '.m3u8'),

  /// Classic extended M3U (`.m3u`).
  m3u('m3u', '.m3u'),

  /// INI-style PLS v2 (`.pls`).
  pls('pls', '.pls'),

  /// XML Shareable Playlist Format (`.xspf`).
  xspf('xspf', '.xspf'),

  /// Portable smart playlist rule document (`.nsp`).
  nsp('nsp', '.nsp');

  const PlaylistExportFormat(this.id, this.extension);

  /// Query parameter value sent to the backend.
  final String id;

  /// File extension with a leading dot.
  final String extension;

  /// Looks up a [PlaylistExportFormat] by its wire [id], defaulting to [m3u8].
  static PlaylistExportFormat fromId(String id) {
    final normalized = id.trim().toLowerCase();
    for (final value in values) {
      if (value.id == normalized) return value;
    }
    return PlaylistExportFormat.m3u8;
  }
}

/// One song from an imported playlist file that could not be matched to a
/// readable track on this Quark.
class PlaylistImportUnmatched {
  /// Creates an unmatched track record.
  const PlaylistImportUnmatched({
    required this.index,
    required this.title,
    this.artist = '',
    this.album = '',
    this.rawPath = '',
    this.reason = '',
    this.remote = false,
  });

  /// Parses one item from `unmatched` in `POST /api/v1/music/playlists/import`.
  factory PlaylistImportUnmatched.fromJson(Map<String, dynamic> json) =>
      PlaylistImportUnmatched(
        index: (json['index'] as num?)?.toInt() ?? 0,
        title: json['title']?.toString() ?? '',
        artist: json['artist']?.toString() ?? '',
        album: json['album']?.toString() ?? '',
        rawPath: json['rawPath']?.toString() ?? '',
        reason: json['reason']?.toString() ?? '',
        remote: json['remote'] == true,
      );

  /// Zero-based position of the entry in the imported file.
  final int index;

  /// Track title or file stem.
  final String title;

  /// Track artist, empty when absent.
  final String artist;

  /// Album title, empty when absent.
  final String album;

  /// Raw path or URI written in the imported file.
  final String rawPath;

  /// Plain reason the song could not be matched.
  final String reason;

  /// True when the entry was a remote stream URL skipped during import.
  final bool remote;

  /// Maps this app model into a package-layer [PlaylistIoMissingEntry].
  PlaylistIoMissingEntry toPackageEntry() => PlaylistIoMissingEntry(
    title: title,
    artist: artist,
    rawPath: rawPath,
    reason: reason,
    remote: remote,
  );
}

/// Response returned by `POST /api/v1/music/playlists/import`.
class PlaylistImportResult {
  /// Creates a playlist import result.
  const PlaylistImportResult({
    required this.playlist,
    required this.totalCount,
    required this.matchedCount,
    required this.unmatchedCount,
    this.matchedExact = 0,
    this.matchedRelocated = 0,
    this.matchedByTags = 0,
    this.skippedRemote = 0,
    this.unmatched = const [],
  });

  /// Parses the JSON response from `POST /api/v1/music/playlists/import`.
  factory PlaylistImportResult.fromJson(Map<String, dynamic> json) =>
      PlaylistImportResult(
        playlist: MusicPlaylist.fromJson(
          json['playlist'] is Map<String, dynamic>
              ? json['playlist'] as Map<String, dynamic>
              : const {},
        ),
        totalCount: (json['totalCount'] as num?)?.toInt() ?? 0,
        matchedCount: (json['matchedCount'] as num?)?.toInt() ?? 0,
        unmatchedCount: (json['unmatchedCount'] as num?)?.toInt() ?? 0,
        matchedExact: (json['matchedExact'] as num?)?.toInt() ?? 0,
        matchedRelocated: (json['matchedRelocated'] as num?)?.toInt() ?? 0,
        matchedByTags: (json['matchedByTags'] as num?)?.toInt() ?? 0,
        skippedRemote: (json['skippedRemote'] as num?)?.toInt() ?? 0,
        unmatched: [
          for (final item
              in (json['unmatched'] is List
                      ? json['unmatched'] as List
                      : const [])
                  .whereType<Map<String, dynamic>>())
            PlaylistImportUnmatched.fromJson(item),
        ],
      );

  /// The newly saved `.m3u8` playlist on this Quark.
  final MusicPlaylist playlist;

  /// Total entries found in the imported file.
  final int totalCount;

  /// Number of entries matched to readable tracks on this Quark.
  final int matchedCount;

  /// Number of entries that could not be matched.
  final int unmatchedCount;

  /// Entries matched by exact relative or canonical path.
  final int matchedExact;

  /// Entries matched after relocating across folders or audio formats.
  final int matchedRelocated;

  /// Entries matched by normalized title, artist, and duration tags.
  final int matchedByTags;

  /// Remote stream URL entries skipped during local-first import.
  final int skippedRemote;

  /// Ordered list of unmatched entries.
  final List<PlaylistImportUnmatched> unmatched;

  /// Maps this response into the package widget's [PlaylistIoImportSummary].
  PlaylistIoImportSummary toPackageSummary() => PlaylistIoImportSummary(
    playlistName: playlist.name,
    totalCount: totalCount,
    matchedCount: matchedCount,
    unmatchedCount: unmatchedCount,
    matchedExact: matchedExact,
    matchedRelocated: matchedRelocated,
    matchedByTags: matchedByTags,
    skippedRemote: skippedRemote,
    missingEntries: [for (final item in unmatched) item.toPackageEntry()],
  );
}
