import 'package:quark_widgets/quark_widgets.dart';

/// Embedded metadata tags read directly from an audio file by
/// `GET /api/v0/music/tags`, without library fallbacks (#4370).
class MusicTrackTags {
  /// Creates a live tag snapshot for the audio file at [relPath].
  const MusicTrackTags({
    required this.relPath,
    this.serial = '',
    this.title = '',
    this.artist = '',
    this.albumArtist = '',
    this.album = '',
    this.genre = '',
    this.trackNo = 0,
    this.discNo = 0,
    this.year = 0,
    this.editable = false,
  });

  /// Parses the JSON object returned by `GET /api/v0/music/tags`.
  factory MusicTrackTags.fromJson(Map<String, dynamic> json) => MusicTrackTags(
    serial: json['serial']?.toString() ?? '',
    relPath: json['relPath']?.toString() ?? '',
    title: json['title']?.toString() ?? '',
    artist: json['artist']?.toString() ?? '',
    albumArtist: json['albumArtist']?.toString() ?? '',
    album: json['album']?.toString() ?? '',
    genre: json['genre']?.toString() ?? '',
    trackNo: (json['trackNo'] as num?)?.toInt() ?? 0,
    discNo: (json['discNo'] as num?)?.toInt() ?? 0,
    year: (json['year'] as num?)?.toInt() ?? 0,
    editable: json['editable'] == true,
  );

  /// The device holding the file, empty for the internal drive.
  final String serial;

  /// The file's path within its device's files namespace.
  final String relPath;

  /// Embedded track title, empty when absent.
  final String title;

  /// Embedded track artist, empty when absent.
  final String artist;

  /// Embedded album artist, empty when absent.
  final String albumArtist;

  /// Embedded album title, empty when absent.
  final String album;

  /// Embedded genre, empty when absent.
  final String genre;

  /// Embedded track number, 0 when absent.
  final int trackNo;

  /// Embedded disc number, 0 when absent.
  final int discNo;

  /// Embedded release year, 0 when absent.
  final int year;

  /// Whether Quark supports rewriting tags for this file's format.
  final bool editable;

  /// Converts these tags into [MusicTagValues] for `MusicTagEditorDialog`.
  MusicTagValues toTagValues() => MusicTagValues(
    title: title,
    artist: artist,
    albumArtist: albumArtist,
    album: album,
    genre: genre,
    trackNo: trackNo > 0 ? trackNo : null,
    discNo: discNo > 0 ? discNo : null,
    year: year > 0 ? year : null,
  );
}
