import 'package:flutter/foundation.dart';

/// Outcome of `POST /api/v1/reading/time` (#4917): how many seconds were
/// stored for a book on one local day after clamping, and whether history
/// recording was on.
@immutable
class RecordedReadingTime {
  /// Creates a recorded-time outcome.
  const RecordedReadingTime({
    this.day = '',
    this.deviceSerial = '',
    this.relPath = '',
    this.title = '',
    this.addedSeconds = 0,
    this.bookSeconds = 0,
    this.daySeconds = 0,
    this.recorded = true,
  });

  /// Reads the JSON body returned by `POST /api/v1/reading/time`.
  factory RecordedReadingTime.fromJson(Map<String, dynamic> json) =>
      RecordedReadingTime(
        day: json['day']?.toString() ?? '',
        deviceSerial: json['deviceSerial']?.toString() ?? '',
        relPath: json['relPath']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        addedSeconds: (json['addedSeconds'] as num?)?.toInt() ?? 0,
        bookSeconds: (json['bookSeconds'] as num?)?.toInt() ?? 0,
        daySeconds: (json['daySeconds'] as num?)?.toInt() ?? 0,
        recorded: json['recorded'] != false,
      );

  /// The reader's local calendar day, `YYYY-MM-DD`.
  final String day;

  /// The drive the book is on; empty for the internal drive.
  final String deviceSerial;

  /// The book's canonical files-relative path.
  final String relPath;

  /// The book's title kept with the reading day.
  final String title;

  /// Seconds actually added after per-call and per-day clamps.
  final int addedSeconds;

  /// Total seconds recorded on this book for [day].
  final int bookSeconds;

  /// Total seconds recorded across all books for [day].
  final int daySeconds;

  /// False when the account has `readingHistoryEnabled` turned off.
  final bool recorded;
}

/// One local calendar day's total reading seconds from
/// `GET /api/v1/reading/stats` (#4917).
@immutable
class ReadingDayTotal {
  /// Creates a day total.
  const ReadingDayTotal({required this.day, required this.seconds});

  /// Reads one entry of `days` in `GET /api/v1/reading/stats`.
  factory ReadingDayTotal.fromJson(Map<String, dynamic> json) =>
      ReadingDayTotal(
        day: json['day']?.toString() ?? '',
        seconds: (json['seconds'] as num?)?.toInt() ?? 0,
      );

  /// The reader's local date, `YYYY-MM-DD`.
  final String day;

  /// Total seconds read across all books on [day].
  final int seconds;
}

/// Total reading seconds for one book in a stats date range (#4917).
@immutable
class ReadingBookTotal {
  /// Creates a per-book total.
  const ReadingBookTotal({
    required this.title,
    required this.seconds,
    this.deviceSerial = '',
    this.relPath = '',
    this.deleted = false,
  });

  /// Reads one entry of `books` in `GET /api/v1/reading/stats`.
  factory ReadingBookTotal.fromJson(Map<String, dynamic> json) =>
      ReadingBookTotal(
        deviceSerial: json['deviceSerial']?.toString() ?? '',
        relPath: (json['relPath']?.toString() ?? '').replaceAll(
          RegExp(r'^/+|/+$'),
          '',
        ),
        title: json['title']?.toString() ?? '',
        seconds: (json['seconds'] as num?)?.toInt() ?? 0,
        deleted: json['deleted'] == true,
      );

  /// The drive the book is on; empty for the internal drive or a deleted book.
  final String deviceSerial;

  /// The book's files-relative path; empty for a deleted book.
  final String relPath;

  /// The book's title, or its last known title when deleted.
  final String title;

  /// Total seconds read in this book over the requested range.
  final int seconds;

  /// True when the book file is gone or unreadable and only its title stays.
  final bool deleted;

  /// Stable book key matching `Book.key`, or empty when [deleted].
  String get key => deleted
      ? ''
      : (deviceSerial.isEmpty ? relPath : '${deviceSerial}_$relPath');
}

/// One book the reader finished during a stats date range (#4917).
@immutable
class FinishedBookEntry {
  /// Creates a finished book entry.
  const FinishedBookEntry({
    required this.relPath,
    required this.name,
    required this.title,
    this.deviceSerial = '',
    this.finishedAt,
  });

  /// Reads one entry of `finishedBooks` in `GET /api/v1/reading/stats`.
  factory FinishedBookEntry.fromJson(Map<String, dynamic> json) =>
      FinishedBookEntry(
        deviceSerial: json['deviceSerial']?.toString() ?? '',
        relPath: (json['relPath']?.toString() ?? '').replaceAll(
          RegExp(r'^/+|/+$'),
          '',
        ),
        name: json['name']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        finishedAt: DateTime.tryParse(json['finishedAt']?.toString() ?? ''),
      );

  /// The drive the book is on; empty for the internal drive.
  final String deviceSerial;

  /// The book's files-relative path.
  final String relPath;

  /// The last path segment of [relPath].
  final String name;

  /// The book's title from the library index, or its file name stem.
  final String title;

  /// When the book was marked finished, if known.
  final DateTime? finishedAt;

  /// Stable book key matching `Book.key`.
  String get key => deviceSerial.isEmpty ? relPath : '${deviceSerial}_$relPath';

  /// Whether the file name indicates a PDF.
  bool get isPdf => name.toLowerCase().endsWith('.pdf');
}

/// The caller's reading statistics for `[from, to]` alongside overall streaks,
/// returned by `GET /api/v1/reading/stats` (#4917).
@immutable
class ReadingStats {
  /// Creates a stats snapshot.
  const ReadingStats({
    this.from = '',
    this.to = '',
    this.days = const [],
    this.books = const [],
    this.currentStreakDays = 0,
    this.longestStreakDays = 0,
    this.finishedBooks = const [],
  });

  /// Reads the JSON body of `GET /api/v1/reading/stats`.
  factory ReadingStats.fromJson(Map<String, dynamic> json) => ReadingStats(
    from: json['from']?.toString() ?? '',
    to: json['to']?.toString() ?? '',
    days: [
      for (final d
          in (json['days'] as List?)?.whereType<Map<String, dynamic>>() ??
              const <Map<String, dynamic>>[])
        ReadingDayTotal.fromJson(d),
    ],
    books: [
      for (final b
          in (json['books'] as List?)?.whereType<Map<String, dynamic>>() ??
              const <Map<String, dynamic>>[])
        ReadingBookTotal.fromJson(b),
    ],
    currentStreakDays: (json['currentStreakDays'] as num?)?.toInt() ?? 0,
    longestStreakDays: (json['longestStreakDays'] as num?)?.toInt() ?? 0,
    finishedBooks: [
      for (final f
          in (json['finishedBooks'] as List?)
                  ?.whereType<Map<String, dynamic>>() ??
              const <Map<String, dynamic>>[])
        FinishedBookEntry.fromJson(f),
    ],
  );

  /// Inclusive `YYYY-MM-DD` range start.
  final String from;

  /// Inclusive `YYYY-MM-DD` range end.
  final String to;

  /// Non-zero reading days in `[from, to]`, ascending by date.
  final List<ReadingDayTotal> days;

  /// Per-book totals in `[from, to]`, most read first.
  final List<ReadingBookTotal> books;

  /// Consecutive reading days ending on [to] (or the day before [to]).
  final int currentStreakDays;

  /// Longest consecutive run of reading days across all recorded history.
  final int longestStreakDays;

  /// Books finished in `[from, to]`, most recently finished first.
  final List<FinishedBookEntry> finishedBooks;
}
