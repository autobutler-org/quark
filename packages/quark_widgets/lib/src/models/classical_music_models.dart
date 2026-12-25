// cspell:ignore COMPOSERSORT
import 'package:flutter/foundation.dart';

/// Immutable composer summary rendered by [ClassicalComposerTile].
@immutable
class ClassicalComposerItem {
  /// Creates a composer summary item.
  const ClassicalComposerItem({
    required this.name,
    this.sortName = '',
    this.workCount = 0,
    this.recordingCount = 0,
    this.trackCount = 0,
  });

  /// Natural display name from embedded `COMPOSER` tags.
  final String name;

  /// Optional sort name from `COMPOSERSORT`.
  final String sortName;

  /// Number of grouped works credited to this composer.
  final int workCount;

  /// Number of grouped recordings credited to this composer.
  final int recordingCount;

  /// Total readable tracks credited to this composer.
  final int trackCount;
}

/// Immutable grouped composition summary rendered by [ClassicalWorkTile].
@immutable
class ClassicalWorkItem {
  /// Creates a grouped classical work item.
  const ClassicalWorkItem({
    required this.workKey,
    required this.title,
    this.composer = '',
    this.catalogNo = '',
    this.recordingCount = 0,
    this.trackCount = 0,
  });

  /// Stable canonical work key (`mb:<uuid>` or `nm:<hash>`).
  final String workKey;

  /// Work title from `WORK` or confirmed `GROUPING` tags.
  final String title;

  /// Credited composer(s), or empty when composer was not tagged.
  final String composer;

  /// Normalized composition catalog number (e.g. `Op. 67`, `BWV 1007`).
  final String catalogNo;

  /// Number of distinct recordings of this work the caller can read.
  final int recordingCount;

  /// Total movement/track files belonging to this work.
  final int trackCount;
}

/// Immutable movement row inside [ClassicalRecordingCard].
@immutable
class ClassicalMovementItem {
  /// Creates one movement row.
  const ClassicalMovementItem({
    required this.path,
    required this.title,
    this.serial = '',
    this.movementName = '',
    this.movementNo = 0,
    this.duration,
  });

  /// File path relative to its drive, used as the row's stable key.
  final String path;

  /// Device serial, empty for the internal drive.
  final String serial;

  /// Track title fallback when [movementName] is empty.
  final String title;

  /// Tagged movement name (e.g. `I. Allegro con brio`).
  final String movementName;

  /// Movement number, 0 when untagged.
  final int movementNo;

  /// Playing time, or null when unknown.
  final Duration? duration;

  /// Plain display label preferring [movementName] over [title].
  String get displayName =>
      movementName.trim().isNotEmpty ? movementName.trim() : title;
}

/// Immutable recording of a classical work rendered by [ClassicalRecordingCard].
@immutable
class ClassicalRecordingItem {
  /// Creates one performance recording of a work.
  const ClassicalRecordingItem({
    required this.recordingKey,
    required this.movements,
    this.albumKey = '',
    this.albumTitle = '',
    this.year = 0,
    this.conductor = '',
    this.ensemble = '',
    this.soloist = '',
    this.albumArtist = '',
    this.duration,
  });

  /// Canonical recording key grouping this performance's movements.
  final String recordingKey;

  /// Album key holding this recording, empty when unknown.
  final String albumKey;

  /// Album title from file tags.
  final String albumTitle;

  /// Release or recording year, 0 when untagged.
  final int year;

  /// Credited conductor(s).
  final String conductor;

  /// Credited orchestra or ensemble(s).
  final String ensemble;

  /// Credited soloist(s).
  final String soloist;

  /// Album artist fallback when performer roles are untagged.
  final String albumArtist;

  /// Total duration across all movements, or null when unknown.
  final Duration? duration;

  /// Ordered movement tracks in this recording.
  final List<ClassicalMovementItem> movements;

  /// Plain-language performer line joining available soloist, ensemble, and
  /// conductor tags, falling back cleanly to album artist or album title.
  String get performerSummary {
    final parts = <String>[
      if (soloist.trim().isNotEmpty) soloist.trim(),
      if (ensemble.trim().isNotEmpty) ensemble.trim(),
      if (conductor.trim().isNotEmpty) conductor.trim(),
    ];
    if (parts.isNotEmpty) return parts.join(' · ');
    if (albumArtist.trim().isNotEmpty) return albumArtist.trim();
    if (albumTitle.trim().isNotEmpty) return albumTitle.trim();
    return 'Recording';
  }

  /// Every credited soloist, ensemble and conductor by name, in that order
  /// and without repeats, split out of the `; `-joined tag values. Empty when
  /// no performer role is tagged.
  List<String> get performers {
    final seen = <String>{};
    return [
      for (final joined in [soloist, ensemble, conductor])
        for (final name in joined.split(';'))
          if (name.trim().isNotEmpty && seen.add(name.trim().toLowerCase()))
            name.trim(),
    ];
  }
}

/// Immutable recording a musician took part in, rendered by
/// [ClassicalPersonRecordingTile].
@immutable
class ClassicalPersonRecordingItem {
  /// Creates one recording credit for a musician.
  const ClassicalPersonRecordingItem({
    required this.recordingKey,
    required this.role,
    required this.workTitle,
    this.instrument = '',
    this.workKey = '',
    this.composer = '',
    this.albumKey = '',
    this.albumTitle = '',
    this.year = 0,
  });

  /// Canonical recording key, or the album key when the tracks carry no
  /// grouped work.
  final String recordingKey;

  /// The part the musician played: `conductor`, `ensemble`, `soloist`, or
  /// `performer`.
  final String role;

  /// Tagged instrument or voice (e.g. `piano`), empty when untagged.
  final String instrument;

  /// Canonical work key, empty when the tracks carry no grouped work.
  final String workKey;

  /// Work title, or the album title when the tracks carry no grouped work.
  final String workTitle;

  /// Credited composer(s) of the work, empty when untagged.
  final String composer;

  /// Album key holding this recording, empty when unknown.
  final String albumKey;

  /// Album title from file tags.
  final String albumTitle;

  /// Release or recording year, 0 when untagged.
  final int year;

  /// Plain word for the musician's part: the tagged instrument when there is
  /// one (`Piano`), otherwise `Conductor`, `Ensemble`, `Soloist`, or
  /// `Performer`.
  String get roleLabel {
    final tagged = instrument.trim();
    if (tagged.isNotEmpty) {
      return tagged[0].toUpperCase() + tagged.substring(1);
    }
    return switch (role) {
      'conductor' => 'Conductor',
      'ensemble' => 'Ensemble',
      'soloist' => 'Soloist',
      _ => 'Performer',
    };
  }
}
