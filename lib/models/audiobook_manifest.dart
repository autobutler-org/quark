import 'package:flutter/foundation.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark_widgets/quark_widgets.dart' show ChapterItem;

/// One playable audio file inside an [AudiobookManifest], ordered in playback
/// order with its cumulative [start] offset across the whole book (#4932).
@immutable
class AudiobookTrack {
  /// Describes the file at [relPath], starting at [start] in the book.
  const AudiobookTrack({
    required this.relPath,
    required this.title,
    this.start = Duration.zero,
    this.duration = Duration.zero,
  });

  /// Reads one track from `GET /api/v0/playback/audiobook`.
  factory AudiobookTrack.fromJson(Map<String, dynamic> json) => AudiobookTrack(
    relPath: json['relPath']?.toString() ?? '',
    title: json['title']?.toString() ?? '',
    start: Duration(milliseconds: (json['startMs'] as num?)?.toInt() ?? 0),
    duration: Duration(
      milliseconds: (json['durationMs'] as num?)?.toInt() ?? 0,
    ),
  );

  /// The file's files-relative path.
  final String relPath;

  /// The track's title, or its filename stem.
  final String title;

  /// Cumulative offset from the beginning of the book to this track's start.
  final Duration start;

  /// Length of this audio file; zero when unknown.
  final Duration duration;

  @override
  bool operator ==(Object other) =>
      other is AudiobookTrack &&
      other.relPath == relPath &&
      other.title == title &&
      other.start == start &&
      other.duration == duration;

  @override
  int get hashCode => Object.hash(relPath, title, start, duration);
}

/// One chapter of an [AudiobookManifest], pointing at [trackIndex] and its
/// [start] within that file, as well as its aggregate [bookPosition] from the
/// start of the book (#4932).
@immutable
class AudiobookChapter {
  /// Describes the chapter called [title].
  const AudiobookChapter({
    required this.title,
    this.trackIndex = 0,
    this.start = Duration.zero,
    this.bookPosition = Duration.zero,
    this.duration = Duration.zero,
  });

  /// Reads one chapter from `GET /api/v0/playback/audiobook`.
  factory AudiobookChapter.fromJson(Map<String, dynamic> json) =>
      AudiobookChapter(
        title: json['title']?.toString() ?? '',
        trackIndex: (json['trackIndex'] as num?)?.toInt() ?? 0,
        start: Duration(milliseconds: (json['startMs'] as num?)?.toInt() ?? 0),
        bookPosition: Duration(
          milliseconds: (json['bookMs'] as num?)?.toInt() ?? 0,
        ),
        duration: Duration(
          milliseconds: (json['durationMs'] as num?)?.toInt() ?? 0,
        ),
      );

  /// The chapter's title.
  final String title;

  /// Index into [AudiobookManifest.tracks] holding this chapter.
  final int trackIndex;

  /// Offset within the file at [trackIndex].
  final Duration start;

  /// Aggregate offset from the beginning of the book.
  final Duration bookPosition;

  /// Length of this chapter; zero when unknown.
  final Duration duration;

  @override
  bool operator ==(Object other) =>
      other is AudiobookChapter &&
      other.title == title &&
      other.trackIndex == trackIndex &&
      other.start == start &&
      other.bookPosition == bookPosition &&
      other.duration == duration;

  @override
  int get hashCode =>
      Object.hash(title, trackIndex, start, bookPosition, duration);
}

/// Playback manifest for a single-file audiobook (`.m4b` or audio file) or a
/// one-book-per-folder audiobook from `GET /api/v0/playback/audiobook` (#4932).
///
/// Resume state and bookmarks for a folder audiobook are stored against
/// [relPath] (the folder) using aggregate offsets across [tracks]: [locate]
/// maps a book-level offset to its track and local position, and
/// [bookPositionFor] converts back.
@immutable
class AudiobookManifest {
  /// Describes the audiobook at [relPath] on [deviceSerial].
  const AudiobookManifest({
    required this.relPath,
    required this.title,
    this.deviceSerial = '',
    this.authors = const [],
    this.isFolder = false,
    this.hasCover = false,
    this.coverVersion = '',
    this.duration = Duration.zero,
    this.tracks = const [],
    this.chapters = const [],
  });

  /// Reads a manifest from `GET /api/v0/playback/audiobook`.
  factory AudiobookManifest.fromJson(Map<String, dynamic> json) =>
      AudiobookManifest(
        relPath: (json['relPath']?.toString() ?? '').replaceAll(
          RegExp(r'^/+|/+$'),
          '',
        ),
        deviceSerial: json['deviceSerial']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        authors: [
          for (final a in (json['authors'] as List?) ?? const [])
            if (a.toString().isNotEmpty) a.toString(),
        ],
        isFolder: json['isFolder'] == true,
        hasCover: json['hasCover'] == true,
        coverVersion: json['coverVersion']?.toString() ?? '',
        duration: Duration(
          milliseconds: (json['durationMs'] as num?)?.toInt() ?? 0,
        ),
        tracks: [
          for (final t in (json['tracks'] as List?) ?? const [])
            if (t is Map<String, dynamic>) AudiobookTrack.fromJson(t),
        ],
        chapters: [
          for (final c in (json['chapters'] as List?) ?? const [])
            if (c is Map<String, dynamic>) AudiobookChapter.fromJson(c),
        ],
      );

  /// The book's files-relative path (file path for `.m4b`, folder path for a
  /// folder audiobook).
  final String relPath;

  /// The drive the book is on; empty for built-in storage.
  final String deviceSerial;

  /// The book's title.
  final String title;

  /// The book's authors, in order.
  final List<String> authors;

  /// Whether this audiobook spans multiple audio files in a folder.
  final bool isFolder;

  /// Whether the Quark can serve cover art for this book.
  final bool hasCover;

  /// Which picture the cover is when someone chose one (#5229); empty for the
  /// book's own.
  final String coverVersion;

  /// Total book duration across all [tracks]; zero when unknown.
  final Duration duration;

  /// Playable audio files in deterministic chapter order.
  final List<AudiobookTrack> tracks;

  /// Unified chapters across all [tracks], ordered by [AudiobookChapter.bookPosition].
  final List<AudiobookChapter> chapters;

  /// Authors joined into one line; empty when unknown.
  String get authorLine => authors.join(', ');

  /// [deviceSerial] or null for the internal drive.
  String? get serialOrNull => deviceSerial.isEmpty ? null : deviceSerial;

  /// [tracks] as [MusicTrack] entries for the play queue.
  List<MusicTrack> toQueueTracks() => [
    for (final t in tracks)
      MusicTrack(
        relPath: t.relPath,
        serial: deviceSerial,
        title: isFolder ? t.title : title,
        artist: authorLine,
        album: title,
        durationMs: t.duration.inMilliseconds,
        hasCover: hasCover,
      ),
  ];

  /// Unified [ChapterItem]s keyed by aggregate book position, for the chapter
  /// bar and sheet.
  List<ChapterItem> get chapterItems => [
    for (final c in chapters)
      ChapterItem(start: c.bookPosition, title: c.title),
  ];

  /// Index of the track at [trackRelPath] in [tracks], or -1 when absent.
  int trackIndexOf(String trackRelPath) {
    for (var i = 0; i < tracks.length; i++) {
      if (tracks[i].relPath == trackRelPath) return i;
    }
    return -1;
  }

  /// Maps an aggregate [bookPosition] to the track index and local position
  /// within that track.
  ({int trackIndex, Duration position}) locate(Duration bookPosition) {
    if (tracks.isEmpty) {
      return (trackIndex: 0, position: Duration.zero);
    }
    if (bookPosition <= Duration.zero) {
      return (trackIndex: 0, position: Duration.zero);
    }
    var idx = 0;
    for (var i = 0; i < tracks.length; i++) {
      if (tracks[i].start <= bookPosition) {
        idx = i;
      } else {
        break;
      }
    }
    final track = tracks[idx];
    var local = bookPosition - track.start;
    if (local.isNegative) local = Duration.zero;
    if (track.duration > Duration.zero && local > track.duration) {
      local = track.duration;
    }
    return (trackIndex: idx, position: local);
  }

  /// Converts a local [trackPosition] inside [tracks][trackIndex] back to an
  /// aggregate offset from the start of the book.
  Duration bookPositionFor(int trackIndex, Duration trackPosition) {
    if (tracks.isEmpty) return trackPosition;
    final idx = trackIndex.clamp(0, tracks.length - 1);
    final local = trackPosition.isNegative ? Duration.zero : trackPosition;
    return tracks[idx].start + local;
  }
}
