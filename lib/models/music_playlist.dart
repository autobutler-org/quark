import 'package:quark/models/music_track.dart';

/// Reference to a track passed when creating, updating, or appending to a
/// playlist (`serial` empty for the internal drive, `relPath` within the
/// device's files namespace or a missing entry's raw M3U8 path).
typedef MusicPlaylistTrackRef = ({String serial, String relPath});

/// One summary entry returned by `GET /api/v0/music/playlists`.
class MusicPlaylistSummary {
  const MusicPlaylistSummary({
    required this.name,
    this.kind = 'static',
    this.ruleSummary = '',
    this.trackCount = 0,
    this.missingCount = 0,
    this.durationMs = 0,
    this.coverSerial = '',
    this.coverPath = '',
    this.updatedAt,
  });

  /// Parses one item from `GET /api/v0/music/playlists`.
  factory MusicPlaylistSummary.fromJson(Map<String, dynamic> json) =>
      MusicPlaylistSummary(
        name: json['name']?.toString() ?? '',
        kind: json['kind']?.toString() ?? 'static',
        ruleSummary: json['ruleSummary']?.toString() ?? '',
        trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
        missingCount: (json['missingCount'] as num?)?.toInt() ?? 0,
        durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
        coverSerial: json['coverSerial']?.toString() ?? '',
        coverPath: json['coverPath']?.toString() ?? '',
        updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? ''),
      );

  /// The playlist's display name (file stem without `.m3u8` or `.nsp`).
  final String name;

  /// `'static'` for `.m3u8` playlists or `'smart'` for `.nsp` rule playlists.
  final String kind;

  /// True when this summary represents a rule-backed smart playlist.
  bool get isSmart => kind == 'smart';

  /// Plain-English summary of a smart playlist's rules, empty for static lists.
  final String ruleSummary;

  /// Total entries in the playlist, including missing tracks.
  final int trackCount;

  /// Entries whose files are missing or unreadable.
  final int missingCount;

  /// Sum of known track durations in milliseconds.
  final int durationMs;

  /// Device serial of the representative cover track, empty for internal.
  final String coverSerial;

  /// Files-namespace path of the representative cover track, empty when none.
  final String coverPath;

  /// Last modification time of the `.m3u8` file on disk.
  final DateTime? updatedAt;
}

/// One ordered entry in a playlist returned by `GET /api/v0/music/playlists/{name}`.
class MusicPlaylistTrack {
  const MusicPlaylistTrack({
    required this.relPath,
    this.serial = '',
    this.rawPath = '',
    this.missing = false,
    this.title = '',
    this.artist = '',
    this.albumArtist = '',
    this.album = '',
    this.albumKey = '',
    this.genre = '',
    this.durationMs = 0,
    this.hasCover = false,
  });

  /// Parses one entry from a playlist's `tracks` array.
  factory MusicPlaylistTrack.fromJson(Map<String, dynamic> json) =>
      MusicPlaylistTrack(
        serial: json['serial']?.toString() ?? '',
        relPath: json['relPath']?.toString() ?? '',
        rawPath: json['rawPath']?.toString() ?? '',
        missing: json['missing'] == true,
        title: json['title']?.toString() ?? '',
        artist: json['artist']?.toString() ?? '',
        albumArtist: json['albumArtist']?.toString() ?? '',
        album: json['album']?.toString() ?? '',
        albumKey: json['albumKey']?.toString() ?? '',
        genre: json['genre']?.toString() ?? '',
        durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
        hasCover: json['hasCover'] == true,
      );

  /// Device holding the file, empty for the internal drive.
  final String serial;

  /// Canonical path within the device's files namespace, or [rawPath] when unresolvable.
  final String relPath;

  /// Path line as stored in the `.m3u8` file.
  final String rawPath;

  /// True when the track file is missing or not readable by the signed-in user.
  final bool missing;

  /// Display title from the library or `#EXTINF` / file stem.
  final String title;

  /// Track artist, empty when unknown or missing.
  final String artist;

  /// Album artist, empty when unknown or missing.
  final String albumArtist;

  /// Album title, empty when unknown or missing.
  final String album;

  /// Album identity key, empty when unknown or missing.
  final String albumKey;

  /// Genre, empty when unknown or missing.
  final String genre;

  /// Playing time in milliseconds, 0 when unknown.
  final int durationMs;

  /// Whether cover art is available for this track.
  final bool hasCover;

  /// Converts an available entry into a [MusicTrack] for the play queue.
  MusicTrack toMusicTrack() => MusicTrack(
    relPath: relPath,
    serial: serial,
    title: title,
    artist: artist,
    albumArtist: albumArtist,
    album: album,
    albumKey: albumKey,
    genre: genre,
    durationMs: durationMs,
    hasCover: hasCover,
  );

  /// Reference payload used when saving reordered or filtered playlist entries.
  MusicPlaylistTrackRef toRef() => (serial: serial, relPath: relPath);
}

/// A full playlist with its ordered tracks.
class MusicPlaylist {
  const MusicPlaylist({
    required this.name,
    this.trackCount = 0,
    this.missingCount = 0,
    this.durationMs = 0,
    this.updatedAt,
    this.tracks = const [],
  });

  /// Parses a playlist response from `/api/v0/music/playlists/{name}`.
  factory MusicPlaylist.fromJson(Map<String, dynamic> json) => MusicPlaylist(
    name: json['name']?.toString() ?? '',
    trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
    missingCount: (json['missingCount'] as num?)?.toInt() ?? 0,
    durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
    updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? ''),
    tracks: [
      for (final item
          in (json['tracks'] is List ? json['tracks'] as List : const [])
              .whereType<Map<String, dynamic>>())
        MusicPlaylistTrack.fromJson(item),
    ],
  );

  /// The playlist's display name.
  final String name;

  /// Total entries in [tracks], including missing tracks.
  final int trackCount;

  /// Entries in [tracks] marked [MusicPlaylistTrack.missing].
  final int missingCount;

  /// Sum of known track durations in milliseconds.
  final int durationMs;

  /// Last modification time of the `.m3u8` file on disk.
  final DateTime? updatedAt;

  /// Ordered entries, including missing tracks.
  final List<MusicPlaylistTrack> tracks;

  /// Available tracks in playlist order, ready for playback.
  List<MusicTrack> get playableTracks => [
    for (final track in tracks)
      if (!track.missing) track.toMusicTrack(),
  ];

  /// Returns a copy with [tracks] replaced and summary counts recomputed.
  MusicPlaylist withTracks(List<MusicPlaylistTrack> nextTracks) {
    var missing = 0;
    var duration = 0;
    for (final t in nextTracks) {
      if (t.missing) missing++;
      if (t.durationMs > 0) duration += t.durationMs;
    }
    return MusicPlaylist(
      name: name,
      trackCount: nextTracks.length,
      missingCount: missing,
      durationMs: duration,
      updatedAt: updatedAt,
      tracks: nextTracks,
    );
  }
}
