/// A capture date as the Quark keeps a correction (#4174): the moment the
/// photo was taken, and the time zone it was taken in when known.
class PhotoDateValue {
  /// The moment, in UTC.
  final DateTime takenAt;

  /// The time zone, minutes east of UTC; null when unknown.
  final int? offsetMinutes;

  const PhotoDateValue({required this.takenAt, this.offsetMinutes});

  /// Reads the Quark's `{takenAt, offsetMinutes}`, or null for a date that
  /// does not parse.
  static PhotoDateValue? fromJson(Map<String, dynamic> json) {
    final takenAt = DateTime.tryParse(json['takenAt'] as String? ?? '');
    if (takenAt == null) return null;
    return PhotoDateValue(
      takenAt: takenAt.toUtc(),
      offsetMinutes: json['offsetMinutes'] as int?,
    );
  }

  Map<String, dynamic> toJson() => {
    'takenAt': takenAt.toUtc().toIso8601String(),
    'offsetMinutes': ?offsetMinutes,
  };
}

/// One photo's correction before a change, null [edit] for none: the Quark
/// returns these from a change, and Undo sends them back.
class PhotoDateEdit {
  final String serial;
  final String relPath;
  final PhotoDateValue? edit;

  const PhotoDateEdit({required this.serial, required this.relPath, this.edit});

  factory PhotoDateEdit.fromJson(Map<String, dynamic> json) => PhotoDateEdit(
    serial: json['serial'] as String? ?? '',
    relPath: json['relPath'] as String? ?? '',
    edit: json['edit'] is Map<String, dynamic>
        ? PhotoDateValue.fromJson(json['edit'] as Map<String, dynamic>)
        : null,
  );

  Map<String, dynamic> toJson() => {
    'serial': serial,
    'relPath': relPath,
    'edit': edit?.toJson(),
  };
}

/// What a date change did: how many photos changed, how many had no date to
/// shift, and what Undo puts back.
class PhotoDatesResult {
  final int changed;

  /// Photos a shift or a zone change left alone because they have no date.
  final int skipped;

  /// Each changed photo's correction before the change.
  final List<PhotoDateEdit> previous;

  const PhotoDatesResult({
    this.changed = 0,
    this.skipped = 0,
    this.previous = const [],
  });

  factory PhotoDatesResult.fromJson(Map<String, dynamic> json) =>
      PhotoDatesResult(
        changed: json['changed'] as int? ?? 0,
        skipped: (json['skipped'] as List<dynamic>? ?? const []).length,
        previous: [
          for (final p in json['previous'] as List<dynamic>? ?? const [])
            PhotoDateEdit.fromJson(p as Map<String, dynamic>),
        ],
      );

  /// This result and [other] together, for a change sent in several parts.
  PhotoDatesResult merge(PhotoDatesResult other) => PhotoDatesResult(
    changed: changed + other.changed,
    skipped: skipped + other.skipped,
    previous: [...previous, ...other.previous],
  );
}

/// The kinds of date change `POST /photos/date` makes.
enum PhotoDateActionKind {
  set('set'),
  shift('shift'),
  zone('zone'),
  revert('revert'),
  restore('restore');

  const PhotoDateActionKind(this.apiValue);

  /// The Quark's name for it.
  final String apiValue;
}

/// One date change, as the person chose it.
class PhotoDateAction {
  final PhotoDateActionKind kind;

  /// For set: the date, as the clock read where the photo was taken. Only
  /// its fields are read, never its own zone.
  final DateTime? wallClock;

  /// For set and zone: the time zone, minutes east of UTC.
  final int? offsetMinutes;

  /// For shift: how far to move each date.
  final Duration? shift;

  /// For restore: what to put back.
  final List<PhotoDateEdit> previous;

  const PhotoDateAction._(
    this.kind, {
    this.wallClock,
    this.offsetMinutes,
    this.shift,
    this.previous = const [],
  });

  /// Every photo was taken at [wallClock] in [offsetMinutes].
  const PhotoDateAction.set(DateTime wallClock, int offsetMinutes)
    : this._(
        PhotoDateActionKind.set,
        wallClock: wallClock,
        offsetMinutes: offsetMinutes,
      );

  /// Move every date by [by].
  const PhotoDateAction.shift(Duration by)
    : this._(PhotoDateActionKind.shift, shift: by);

  /// The photos were taken in [offsetMinutes]; the moment stays.
  const PhotoDateAction.zone(int offsetMinutes)
    : this._(PhotoDateActionKind.zone, offsetMinutes: offsetMinutes);

  /// Back to the camera's date.
  const PhotoDateAction.revert() : this._(PhotoDateActionKind.revert);

  /// Put back [previous], which is Undo.
  const PhotoDateAction.restore(List<PhotoDateEdit> previous)
    : this._(PhotoDateActionKind.restore, previous: previous);
}
