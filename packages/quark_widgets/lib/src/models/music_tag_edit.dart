import 'package:flutter/foundation.dart';

/// Which editable audio metadata field a tag value or mixed marker refers to.
enum MusicTagField {
  /// Track title.
  title,

  /// Track artist.
  artist,

  /// Album artist.
  albumArtist,

  /// Album title.
  album,

  /// Genre.
  genre,

  /// Track number within the disc.
  trackNo,

  /// Disc number within the release.
  discNo,

  /// Release year.
  year,
}

/// The initial tag values shown by `MusicTagEditorDialog`.
///
/// For a single track, [mixed] is empty. For a multi-track edit (such as an
/// album), any field in [mixed] disagrees across the selected tracks and is
/// shown as "Mixed" so it is not overwritten unless the user edits it.
@immutable
class MusicTagValues {
  /// Creates initial tag values for the editor form.
  const MusicTagValues({
    this.title = '',
    this.artist = '',
    this.albumArtist = '',
    this.album = '',
    this.genre = '',
    this.trackNo,
    this.discNo,
    this.year,
    this.mixed = const {},
  });

  /// Merges the tags of one or more tracks into a single form snapshot.
  ///
  /// Fields that match across every item in [items] keep their common value;
  /// fields that disagree are recorded in [mixed] and cleared in the snapshot.
  factory MusicTagValues.merge(List<MusicTagValues> items) {
    if (items.isEmpty) return const MusicTagValues();
    if (items.length == 1) return items.first;

    final first = items.first;
    final mixed = <MusicTagField>{};

    String pickStr(
      MusicTagField field,
      String Function(MusicTagValues) selector,
    ) {
      final base = selector(first);
      for (var i = 1; i < items.length; i++) {
        if (selector(items[i]) != base) {
          mixed.add(field);
          return '';
        }
      }
      return base;
    }

    int? pickInt(MusicTagField field, int? Function(MusicTagValues) selector) {
      final base = selector(first);
      for (var i = 1; i < items.length; i++) {
        if (selector(items[i]) != base) {
          mixed.add(field);
          return null;
        }
      }
      return base;
    }

    return MusicTagValues(
      title: pickStr(MusicTagField.title, (v) => v.title),
      artist: pickStr(MusicTagField.artist, (v) => v.artist),
      albumArtist: pickStr(MusicTagField.albumArtist, (v) => v.albumArtist),
      album: pickStr(MusicTagField.album, (v) => v.album),
      genre: pickStr(MusicTagField.genre, (v) => v.genre),
      trackNo: pickInt(MusicTagField.trackNo, (v) => v.trackNo),
      discNo: pickInt(MusicTagField.discNo, (v) => v.discNo),
      year: pickInt(MusicTagField.year, (v) => v.year),
      mixed: Set.unmodifiable(mixed),
    );
  }

  /// Track title, empty when untagged or mixed.
  final String title;

  /// Track artist, empty when untagged or mixed.
  final String artist;

  /// Album artist, empty when untagged or mixed.
  final String albumArtist;

  /// Album title, empty when untagged or mixed.
  final String album;

  /// Genre, empty when untagged or mixed.
  final String genre;

  /// Track number, or null when untagged or mixed.
  final int? trackNo;

  /// Disc number, or null when untagged or mixed.
  final int? discNo;

  /// Release year, or null when untagged or mixed.
  final int? year;

  /// Fields whose values disagree across tracks in a multi-track edit.
  final Set<MusicTagField> mixed;
}

/// Only the metadata fields the user changed in `MusicTagEditorDialog`.
///
/// A null field is left untouched on the file. An empty string (`''`) or `0`
/// clears that tag from the file.
@immutable
class MusicTagPatch {
  /// Creates a patch containing only the fields to update.
  const MusicTagPatch({
    this.title,
    this.artist,
    this.albumArtist,
    this.album,
    this.genre,
    this.trackNo,
    this.discNo,
    this.year,
  });

  /// New track title, `''` to clear, or null to leave unchanged.
  final String? title;

  /// New track artist, `''` to clear, or null to leave unchanged.
  final String? artist;

  /// New album artist, `''` to clear, or null to leave unchanged.
  final String? albumArtist;

  /// New album title, `''` to clear, or null to leave unchanged.
  final String? album;

  /// New genre, `''` to clear, or null to leave unchanged.
  final String? genre;

  /// New track number, `0` to clear, or null to leave unchanged.
  final int? trackNo;

  /// New disc number, `0` to clear, or null to leave unchanged.
  final int? discNo;

  /// New release year, `0` to clear, or null to leave unchanged.
  final int? year;

  /// Whether no field has been changed.
  bool get isEmpty =>
      title == null &&
      artist == null &&
      albumArtist == null &&
      album == null &&
      genre == null &&
      trackNo == null &&
      discNo == null &&
      year == null;

  /// Encodes only the non-null fields for `PATCH /api/v0/music/tags`.
  Map<String, Object> toJson() => {
    'title': ?title,
    'artist': ?artist,
    'albumArtist': ?albumArtist,
    'album': ?album,
    'genre': ?genre,
    'trackNo': ?trackNo,
    'discNo': ?discNo,
    'year': ?year,
  };

  @override
  bool operator ==(Object other) =>
      other is MusicTagPatch &&
      other.title == title &&
      other.artist == artist &&
      other.albumArtist == albumArtist &&
      other.album == album &&
      other.genre == genre &&
      other.trackNo == trackNo &&
      other.discNo == discNo &&
      other.year == year;

  @override
  int get hashCode => Object.hash(
    title,
    artist,
    albumArtist,
    album,
    genre,
    trackNo,
    discNo,
    year,
  );
}
