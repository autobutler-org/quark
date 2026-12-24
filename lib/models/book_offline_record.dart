import 'package:flutter/foundation.dart';
import 'package:quark/models/book.dart';

/// Which on-device bundle shape a saved book uses (#4920):
/// - [reflowable]: `manifest.json`, `chapters/<index>.ndjson`, and `parts/*`.
/// - [pdf]: original `book.pdf` streamed directly for `pdfrx`.
/// - [comic]: `comic_manifest.json` and `pages/<index>.bin`.
enum BookOfflineBundleKind {
  /// Reflowable books (EPUB, MOBI, AZW3, AZW, FB2, FBZ, TXT).
  reflowable,

  /// PDF documents (`.pdf`).
  pdf,

  /// Comic archives (`.cbz`, `.cbr`, `.cb7`, `.cbt`).
  comic;

  /// Parses a serialized [BookOfflineBundleKind] name, defaulting to
  /// [reflowable] when unrecognized.
  static BookOfflineBundleKind parse(String? raw) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return BookOfflineBundleKind.reflowable;
  }

  /// Picks the bundle kind for [book].
  static BookOfflineBundleKind forBook(Book book) {
    if (book.isPdf) return BookOfflineBundleKind.pdf;
    if (book.isComic) return BookOfflineBundleKind.comic;
    return BookOfflineBundleKind.reflowable;
  }
}

/// Metadata persisted in `index.json` and `meta.json` for one book kept on
/// this device (#4920).
@immutable
class BookOfflineRecord {
  /// Creates a persisted offline book record.
  const BookOfflineRecord({
    required this.bookKey,
    required this.path,
    required this.fileName,
    required this.bundleKind,
    required this.bundleBytes,
    required this.downloadedAt,
    this.deviceSerial = '',
    this.deviceName = '',
    this.title = '',
    this.authors = const [],
    this.series = '',
    this.seriesIndex = 0,
    this.size = 0,
    this.mtime = 0,
    this.format = '',
    this.hasCover = false,
    this.coverVersion = '',
  });

  /// Creates a record snapshot from [book] after its bundle has been written.
  factory BookOfflineRecord.fromBook(
    Book book, {
    required int bundleBytes,
    required DateTime downloadedAt,
    BookOfflineBundleKind? bundleKind,
    bool? hasCover,
  }) => BookOfflineRecord(
    bookKey: book.key,
    deviceSerial: book.deviceSerial,
    deviceName: book.deviceName,
    path: book.path,
    fileName: book.fileName,
    title: book.title,
    authors: book.authors,
    series: book.series,
    seriesIndex: book.seriesIndex,
    size: book.size,
    mtime: book.mtime,
    format: book.format,
    hasCover: hasCover ?? book.hasCover,
    coverVersion: book.coverVersion,
    bundleKind: bundleKind ?? BookOfflineBundleKind.forBook(book),
    bundleBytes: bundleBytes,
    downloadedAt: downloadedAt.toUtc(),
  );

  /// Decodes a JSON object from `index.json` or `meta.json`, or returns null
  /// when required fields are missing or malformed.
  static BookOfflineRecord? fromJson(Map<String, dynamic> json) {
    final path = (json['path'] as String? ?? '').trim();
    final fileName = (json['fileName'] as String? ?? '').trim();
    final downloadedAt = DateTime.tryParse(
      json['downloadedAt'] as String? ?? '',
    );
    if (path.isEmpty || fileName.isEmpty || downloadedAt == null) return null;
    final serial = (json['deviceSerial'] as String? ?? '').trim();
    final key = (json['bookKey'] as String? ?? '').trim();
    final resolvedKey = key.isNotEmpty
        ? key
        : (serial.isEmpty ? path : '${serial}_$path');
    return BookOfflineRecord(
      bookKey: resolvedKey,
      deviceSerial: serial,
      deviceName: json['deviceName'] as String? ?? '',
      path: path,
      fileName: fileName,
      title: json['title'] as String? ?? '',
      authors: [
        for (final a in (json['authors'] as List?) ?? const <Object?>[])
          if (a.toString().isNotEmpty) a.toString(),
      ],
      series: json['series'] as String? ?? '',
      seriesIndex: (json['seriesIndex'] as num?)?.toDouble() ?? 0,
      size: (json['size'] as num?)?.toInt() ?? 0,
      mtime: (json['mtime'] as num?)?.toInt() ?? 0,
      format: json['format'] as String? ?? '',
      hasCover: json['hasCover'] == true,
      coverVersion: json['coverVersion'] as String? ?? '',
      bundleKind: BookOfflineBundleKind.parse(json['bundleKind'] as String?),
      bundleBytes: (json['bundleBytes'] as num?)?.toInt() ?? 0,
      downloadedAt: downloadedAt.toUtc(),
    );
  }

  /// Stable book key matching [Book.key].
  final String bookKey;

  /// Drive serial on the Quark; empty for built-in storage.
  final String deviceSerial;

  /// Drive display name when known.
  final String deviceName;

  /// Canonical files-relative path of the book.
  final String path;

  /// Base file name of the book.
  final String fileName;

  /// Book title, or empty when the book has none.
  final String title;

  /// Book authors in order.
  final List<String> authors;

  /// Series name, or empty when not in a series.
  final String series;

  /// Book index in [series], or 0 when unset.
  final double seriesIndex;

  /// Original file size in bytes on the Quark.
  final int size;

  /// Original file modification time (Unix seconds) on the Quark.
  final int mtime;

  /// Book format string (`epub`, `pdf`, `cbz`, etc.).
  final String format;

  /// Whether a cover image is available for this book.
  final bool hasCover;

  /// Cover version tag for cache invalidation.
  final String coverVersion;

  /// On-device bundle layout for this book.
  final BookOfflineBundleKind bundleKind;

  /// Exact total bytes occupied on disk by this saved book bundle.
  final int bundleBytes;

  /// UTC timestamp when this book finished saving on this device.
  final DateTime downloadedAt;

  /// Display title: [title] when non-empty, else [fileName].
  String get displayTitle => title.isNotEmpty ? title : fileName;

  /// Converts this saved record into a [Book] for offline library rendering,
  /// optionally merging device-local reading progress.
  Book toBook({
    double progress = 0,
    bool finished = false,
    DateTime? lastRead,
  }) => Book(
    path: path,
    fileName: fileName,
    deviceSerial: deviceSerial,
    deviceName: deviceName,
    title: title,
    authors: authors,
    series: series,
    seriesIndex: seriesIndex,
    size: size,
    mtime: mtime,
    format: format,
    hasCover: hasCover,
    coverVersion: coverVersion,
    progress: progress,
    finished: finished,
    lastRead: lastRead,
  );

  /// Serializes this record for `index.json` / `meta.json`.
  Map<String, Object?> toJson() => {
    'bookKey': bookKey,
    'deviceSerial': deviceSerial,
    'deviceName': deviceName,
    'path': path,
    'fileName': fileName,
    'title': title,
    'authors': authors,
    'series': series,
    'seriesIndex': seriesIndex,
    'size': size,
    'mtime': mtime,
    'format': format,
    'hasCover': hasCover,
    'coverVersion': coverVersion,
    'bundleKind': bundleKind.name,
    'bundleBytes': bundleBytes,
    'downloadedAt': downloadedAt.toUtc().toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      other is BookOfflineRecord &&
      other.bookKey == bookKey &&
      other.deviceSerial == deviceSerial &&
      other.deviceName == deviceName &&
      other.path == path &&
      other.fileName == fileName &&
      other.title == title &&
      listEquals(other.authors, authors) &&
      other.series == series &&
      other.seriesIndex == seriesIndex &&
      other.size == size &&
      other.mtime == mtime &&
      other.format == format &&
      other.hasCover == hasCover &&
      other.coverVersion == coverVersion &&
      other.bundleKind == bundleKind &&
      other.bundleBytes == bundleBytes &&
      other.downloadedAt == downloadedAt;

  @override
  int get hashCode => Object.hash(
    bookKey,
    deviceSerial,
    deviceName,
    path,
    fileName,
    title,
    Object.hashAll(authors),
    series,
    seriesIndex,
    size,
    mtime,
    format,
    hasCover,
    coverVersion,
    bundleKind,
    bundleBytes,
    downloadedAt,
  );
}

/// Live progress of a book download in flight (#4920).
@immutable
class BookOfflineProgress {
  /// Creates a download progress snapshot.
  const BookOfflineProgress({
    required this.completedUnits,
    required this.totalUnits,
    required this.bytesDownloaded,
    this.totalBytes = 0,
  });

  /// Completed units (chapters, image parts, comic pages, or PDF bytes).
  final int completedUnits;

  /// Total known units, or 0 before the manifest or content length arrives.
  final int totalUnits;

  /// Total bytes written so far for this book.
  final int bytesDownloaded;

  /// Estimated or known total bytes, or 0 when unknown.
  final int totalBytes;

  /// Normalized completion fraction in `[0.0, 1.0]`.
  double get fraction {
    if (totalUnits > 0) {
      return (completedUnits / totalUnits).clamp(0.0, 1.0);
    }
    if (totalBytes > 0) {
      return (bytesDownloaded / totalBytes).clamp(0.0, 1.0);
    }
    return 0.0;
  }

  @override
  bool operator ==(Object other) =>
      other is BookOfflineProgress &&
      other.completedUnits == completedUnits &&
      other.totalUnits == totalUnits &&
      other.bytesDownloaded == bytesDownloaded &&
      other.totalBytes == totalBytes;

  @override
  int get hashCode =>
      Object.hash(completedUnits, totalUnits, bytesDownloaded, totalBytes);
}

/// Thrown when saving a book fails because the device does not have enough
/// free disk space (either pre-flight below headroom or `ENOSPC` during
/// streaming writes).
class BookOfflineLowDiskException implements Exception {
  /// Creates a low-disk exception for [bookTitle].
  const BookOfflineLowDiskException({this.bookTitle = ''});

  /// Display title of the book that could not be saved.
  final String bookTitle;

  @override
  String toString() => 'BookOfflineLowDiskException($bookTitle)';
}

/// Thrown when saving a book would exceed the configured offline storage cap.
class BookOfflineLimitExceededException implements Exception {
  /// Creates a storage-limit exception recording [limitBytes].
  const BookOfflineLimitExceededException({required this.limitBytes});

  /// Configured soft storage cap in bytes.
  final int limitBytes;

  @override
  String toString() => 'BookOfflineLimitExceededException($limitBytes)';
}

/// Thrown when a book format (such as an audiobook in v1) is not yet supported
/// for offline saving.
class BookOfflineUnsupportedException implements Exception {
  /// Creates an unsupported-format exception.
  const BookOfflineUnsupportedException([this.format = '']);

  /// Format name that is unsupported.
  final String format;

  @override
  String toString() => 'BookOfflineUnsupportedException($format)';
}

/// Thrown internally when an active offline download is canceled by the user
/// or by removing the book.
class BookOfflineCanceledException implements Exception {
  /// Creates a cancellation marker.
  const BookOfflineCanceledException();

  @override
  String toString() => 'BookOfflineCanceledException';
}
