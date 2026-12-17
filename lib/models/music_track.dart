/// One song in the Quark's music library, as `GET /api/v0/music/tracks`
/// lists it: where its file is, and the tags the Music page shows.
class MusicTrack {
  const MusicTrack({
    required this.relPath,
    this.serial = '',
    this.title = '',
    this.artist = '',
    this.albumArtist = '',
    this.album = '',
    this.albumKey = '',
    this.genre = '',
    this.trackNo = 0,
    this.discNo = 0,
    this.year = 0,
    this.durationMs = 0,
    this.hasCover = false,
  });

  /// Reads one entry of `GET /api/v0/music/tracks`' `tracks`.
  factory MusicTrack.fromJson(Map<String, dynamic> json) => MusicTrack(
    relPath: json['relPath']?.toString() ?? '',
    serial: json['serial']?.toString() ?? '',
    title: json['title']?.toString() ?? '',
    artist: json['artist']?.toString() ?? '',
    albumArtist: json['albumArtist']?.toString() ?? '',
    album: json['album']?.toString() ?? '',
    albumKey: json['albumKey']?.toString() ?? '',
    genre: json['genre']?.toString() ?? '',
    trackNo: (json['trackNo'] as num?)?.toInt() ?? 0,
    discNo: (json['discNo'] as num?)?.toInt() ?? 0,
    year: (json['year'] as num?)?.toInt() ?? 0,
    durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
    hasCover: json['hasCover'] == true,
  );

  /// The track as [MusicTrack.fromJson] reads it, for the play queue saved
  /// on this device (#4764).
  Map<String, Object> toJson() => {
    'relPath': relPath,
    'serial': serial,
    'title': title,
    'artist': artist,
    'albumArtist': albumArtist,
    'album': album,
    'albumKey': albumKey,
    'genre': genre,
    'trackNo': trackNo,
    'discNo': discNo,
    'year': year,
    'durationMs': durationMs,
    'hasCover': hasCover,
  };

  /// The file's path within its device's files.
  final String relPath;

  /// The device holding the file, empty for the internal drive.
  final String serial;

  /// The tagged title, or the file name without its extension.
  final String title;

  /// The track artist, empty when untagged.
  final String artist;

  /// The album artist, the track artist when untagged.
  final String albumArtist;

  /// The album title, empty when untagged.
  final String album;

  /// The album's identity, which `GET /api/v0/music/tracks` filters on.
  final String albumKey;

  /// The genre, empty when untagged.
  final String genre;

  /// Track number, 0 when untagged.
  final int trackNo;

  /// Disc number, 0 when untagged.
  final int discNo;

  /// Release year, 0 when untagged.
  final int year;

  /// The playing time in milliseconds, 0 when unknown.
  final int durationMs;

  /// Whether the file has embedded or folder cover art.
  final bool hasCover;

  /// This track once its file has moved to [newRelPath] on the same drive
  /// (#4930). A title that was only the file's name, with or without its
  /// extension, follows the new name; a tagged one stays.
  MusicTrack movedTo(String newRelPath) {
    String nameOf(String path) => path.split('/').last;
    String stemOf(String name) {
      final dot = name.lastIndexOf('.');
      return dot > 0 ? name.substring(0, dot) : name;
    }

    final oldName = nameOf(relPath);
    final newName = nameOf(newRelPath);
    final newTitle = switch (title) {
      _ when title == oldName => newName,
      _ when title == stemOf(oldName) => stemOf(newName),
      _ => title,
    };
    return MusicTrack(
      relPath: newRelPath,
      serial: serial,
      title: newTitle,
      artist: artist,
      albumArtist: albumArtist,
      album: album,
      albumKey: albumKey,
      genre: genre,
      trackNo: trackNo,
      discNo: discNo,
      year: year,
      durationMs: durationMs,
      hasCover: hasCover,
    );
  }
}
