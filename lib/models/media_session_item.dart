import 'package:flutter/foundation.dart';

/// What a `MediaSession` shows as now playing: a music track, an audiobook,
/// or a book being read aloud (#5429).
///
/// It is a value: two items with the same fields are the same item, so a
/// session only tells the system about an item when a field changed.
@immutable
class MediaSessionItem {
  /// An item called [title], known to the system as [id].
  const MediaSessionItem({
    required this.id,
    required this.title,
    this.artist = '',
    this.album = '',
    this.genre = '',
    this.duration = Duration.zero,
    this.coverPath = '',
    this.coverSerial = '',
  });

  /// What the system tells this item from another by.
  final String id;

  /// The main line: a track's title, or a book's.
  final String title;

  /// The line under the title: a track's artist, or a book's author. Empty
  /// when there is none.
  final String artist;

  /// A track's album, or the chapter being read. Empty when there is none.
  final String album;

  /// A track's genre. Empty when there is none.
  final String genre;

  /// How long the item is where its player has not measured it yet, zero when
  /// that is unknown or, as for a book read aloud, there is no length.
  final Duration duration;

  /// The file on the Quark whose thumbnail is this item's cover. Empty when
  /// it has no cover.
  final String coverPath;

  /// The drive [coverPath] is on. Empty for the Quark's own drive.
  final String coverSerial;

  @override
  bool operator ==(Object other) =>
      other is MediaSessionItem &&
      other.id == id &&
      other.title == title &&
      other.artist == artist &&
      other.album == album &&
      other.genre == genre &&
      other.duration == duration &&
      other.coverPath == coverPath &&
      other.coverSerial == coverSerial;

  @override
  int get hashCode => Object.hash(
    id,
    title,
    artist,
    album,
    genre,
    duration,
    coverPath,
    coverSerial,
  );
}
