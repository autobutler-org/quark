/// Immutable value types for playlist import and export package widgets.
library;

/// One selectable export format option shown in [PlaylistIoExportDialog].
class PlaylistIoExportFormatOption {
  /// Creates an export format choice.
  const PlaylistIoExportFormatOption({
    required this.id,
    required this.label,
    required this.extensionLabel,
    required this.description,
  });

  /// Stable format identifier (such as `'m3u8'`, `'pls'`, or `'xspf'`).
  final String id;

  /// Plain-language format name (for example `'Standard playlist'`).
  final String label;

  /// Quiet secondary extension label (for example `'.m3u8'`).
  final String extensionLabel;

  /// Short plain explanation of where this format works best.
  final String description;
}

/// Default export format options matching Quark's playlist export design.
const List<PlaylistIoExportFormatOption> defaultPlaylistExportOptions = [
  PlaylistIoExportFormatOption(
    id: 'm3u8',
    label: 'Standard playlist',
    extensionLabel: '.m3u8',
    description: 'Works in VLC, foobar2000, Poweramp, and most music players.',
  ),
  PlaylistIoExportFormatOption(
    id: 'pls',
    label: 'Classic playlist',
    extensionLabel: '.pls',
    description: 'For older players and car stereos.',
  ),
  PlaylistIoExportFormatOption(
    id: 'xspf',
    label: 'Detailed playlist',
    extensionLabel: '.xspf',
    description:
        'Keeps full song details so another app can match moved files.',
  ),
];

/// One song from an imported playlist file that could not be matched on this
/// Quark.
class PlaylistIoMissingEntry {
  /// Creates a missing entry record for [PlaylistIoResultDialog].
  const PlaylistIoMissingEntry({
    required this.title,
    this.artist = '',
    this.rawPath = '',
    this.reason = '',
    this.remote = false,
  });

  /// Track title or file stem from the imported playlist.
  final String title;

  /// Track artist when present in the imported playlist.
  final String artist;

  /// Original path or URI written in the imported playlist.
  final String rawPath;

  /// Plain reason the song could not be matched.
  final String reason;

  /// True when the entry was a remote stream URL rather than a local file.
  final bool remote;
}

/// Summary of an imported playlist rendered by [PlaylistIoResultDialog].
class PlaylistIoImportSummary {
  /// Creates an import summary for display.
  const PlaylistIoImportSummary({
    required this.playlistName,
    required this.totalCount,
    required this.matchedCount,
    required this.unmatchedCount,
    this.matchedExact = 0,
    this.matchedRelocated = 0,
    this.matchedByTags = 0,
    this.skippedRemote = 0,
    this.missingEntries = const [],
  });

  /// Name of the newly imported playlist on this Quark.
  final String playlistName;

  /// Total entries found in the imported playlist file.
  final int totalCount;

  /// Number of entries matched to readable songs on this Quark.
  final int matchedCount;

  /// Number of entries that could not be matched (including skipped remote URLs).
  final int unmatchedCount;

  /// Songs matched by exact relative or canonical path.
  final int matchedExact;

  /// Songs matched after relocating across folders or formats.
  final int matchedRelocated;

  /// Songs matched by normalized title, artist, and duration tags.
  final int matchedByTags;

  /// Remote stream URL entries skipped during local-first import.
  final int skippedRemote;

  /// Ordered details for every song that was not matched.
  final List<PlaylistIoMissingEntry> missingEntries;

  /// Plain headline reporting how many songs matched and how many did not.
  String get summaryLine {
    if (unmatchedCount == 0) {
      return totalCount == 1
          ? '1 song found on this Quark'
          : 'All $totalCount songs found on this Quark';
    }
    final verb = unmatchedCount == 1 ? 'is' : 'are';
    return '$matchedCount of $totalCount songs found; '
        '$unmatchedCount $verb not on this Quark';
  }
}
