/// Why an iCalendar import left an event out (#4880), as the Quark codes
/// it in `skippedBy` and `leftOut`.
enum ICalSkipReason {
  /// It repeats in a way the calendar cannot show: yearly, every other
  /// week, on more than one weekday.
  repeat,

  /// The file marks it cancelled, and it was not on the calendar to remove.
  cancelled,

  /// It could not be read as an event: no start, no title, or an end
  /// before its start.
  unreadable,
}

/// A skipped event the import names, so a person can add it by hand.
class ICalLeftOutEvent {
  /// An event left out for [reason], titled [title], starting at [start].
  const ICalLeftOutEvent({
    required this.reason,
    required this.title,
    this.start,
    this.allDay = false,
  });

  /// One entry of the import's `leftOut`, or null for a reason this app
  /// does not know.
  static ICalLeftOutEvent? fromJson(Map<String, dynamic> json) {
    final reason = ICalSkipReason.values.asNameMap()[json['reason']];
    if (reason == null) return null;
    final start = json['start'] as String?;
    return ICalLeftOutEvent(
      reason: reason,
      title: json['title'] as String? ?? '',
      start: start == null ? null : DateTime.tryParse(start),
      allDay: json['allDay'] as bool? ?? false,
    );
  }

  /// Why it was left out.
  final ICalSkipReason reason;

  /// Its title as the file has it; may be empty.
  final String title;

  /// When it starts, or null when the file gives no start that can be read.
  /// An all-day start is midnight UTC on its date.
  final DateTime? start;

  /// Whether [start] is a date rather than a time.
  final bool allDay;
}

/// What an iCalendar import did with each event in the file (#4878, #4880):
/// [imported] added, [updated] already on the calendar and changed to the
/// file's copy, [unchanged] already there as the file has it, [removed]
/// deleted because the file cancels it, and the rest left out, counted by
/// reason in [skippedBy] with up to 20 of each worth a look in [leftOut].
class ICalImportResult {
  /// An import's counts.
  const ICalImportResult({
    this.imported = 0,
    this.updated = 0,
    this.unchanged = 0,
    this.removed = 0,
    this.skippedBy = const {},
    this.leftOut = const [],
  });

  /// The answer of `POST /calendar/ical`. A Quark from before #4880 sends
  /// only a `skipped` total, read as unreadable.
  factory ICalImportResult.fromJson(Map<String, dynamic> json) {
    final by = json['skippedBy'] as Map<String, dynamic>?;
    return ICalImportResult(
      imported: json['imported'] as int? ?? 0,
      updated: json['updated'] as int? ?? 0,
      unchanged: json['unchanged'] as int? ?? 0,
      removed: json['removed'] as int? ?? 0,
      skippedBy: by == null
          ? {ICalSkipReason.unreadable: json['skipped'] as int? ?? 0}
          : {
              for (final reason in ICalSkipReason.values)
                reason: by[reason.name] as int? ?? 0,
            },
      leftOut: [
        for (final entry in json['leftOut'] as List<dynamic>? ?? const [])
          ?ICalLeftOutEvent.fromJson(entry as Map<String, dynamic>),
      ],
    );
  }

  /// Events added.
  final int imported;

  /// Events already on the calendar that the file's copy changed.
  final int updated;

  /// Events already on the calendar as the file has them.
  final int unchanged;

  /// Events the file cancels, deleted.
  final int removed;

  /// Events left out, by why. A reason with none may be missing.
  final Map<ICalSkipReason, int> skippedBy;

  /// Up to 20 left-out events of each reason worth a person's look, in file
  /// order.
  final List<ICalLeftOutEvent> leftOut;

  /// How many were left out for [reason].
  int skipped(ICalSkipReason reason) => skippedBy[reason] ?? 0;
}
