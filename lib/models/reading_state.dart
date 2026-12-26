import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/models/pdf_locator.dart';
import 'package:quark_widgets/quark_widgets.dart' show BookLocator;

/// The signed-in reader's place in one book, as `GET` and `PUT
/// /api/v1/reading` carry it (#4847, #4849).
///
/// The Quark keeps [locator] as an opaque string. The EPUB reader spells it
/// as JSON, `{"chapter":3,"block":12,"offset":40}`: see [bookLocator] and
/// [encodeBookLocator]. The PDF reader spells it `{"page":12,"y":0.4}`: see
/// [pdfLocator] and [PdfLocator.encode].
@immutable
class ReadingState {
  /// Creates a state; the defaults are a book never opened.
  const ReadingState({
    this.locator = '',
    this.progress = 0,
    this.finished = false,
    this.deviceName = '',
    this.startedAt,
    this.finishedAt,
    this.updatedAt,
  });

  /// Reads the body of `GET` or `PUT /api/v1/reading`.
  factory ReadingState.fromJson(Map<String, dynamic> json) => ReadingState(
    locator: json['locator'] as String? ?? '',
    progress: ((json['progress'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
    finished: json['finished'] as bool? ?? false,
    deviceName: json['deviceName'] as String? ?? '',
    startedAt: _parseTime(json['startedAt']),
    finishedAt: _parseTime(json['finishedAt']),
    updatedAt: _parseTime(json['updatedAt']),
  );

  static DateTime? _parseTime(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.tryParse(raw)?.toUtc() : null;

  /// The reader's own spelling of the place; empty when none was saved.
  final String locator;

  /// How far through the book the place is, 0 to 1.
  final double progress;

  /// Whether the reader has marked the book finished.
  final bool finished;

  /// The human-readable name of the device that last saved the state, empty
  /// when none was recorded.
  final String deviceName;

  /// When the book was first opened, in UTC, or null when unread.
  final DateTime? startedAt;

  /// When the book was marked finished, in UTC, or null when unfinished.
  final DateTime? finishedAt;

  /// When the state was last saved on the Quark, in UTC, or null when unread.
  final DateTime? updatedAt;

  /// The EPUB reader's place in [locator], or null when it holds none this
  /// reader can read: empty, another reader's spelling, or damaged.
  BookLocator? get bookLocator => decodeBookLocator(locator);

  /// Decodes a JSON-encoded EPUB [BookLocator], or null when [raw] is empty,
  /// malformed, or holds negative indices.
  static BookLocator? decodeBookLocator(String raw) {
    if (raw.isEmpty) return null;
    try {
      final json = jsonDecode(raw);
      if (json is! Map<String, dynamic>) return null;
      final chapter = json['chapter'];
      final block = json['block'] ?? 0;
      final offset = json['offset'] ?? 0;
      if (chapter is! int || block is! int || offset is! int) return null;
      if (chapter < 0 || block < 0 || offset < 0) return null;
      return BookLocator(chapter: chapter, block: block, offset: offset);
    } on FormatException {
      return null;
    }
  }

  /// The PDF reader's place in [locator], or null when it holds none this
  /// reader can read.
  PdfLocator? get pdfLocator => PdfLocator.parse(locator);

  /// [locator] spelled as [bookLocator] reads it.
  static String encodeBookLocator(BookLocator locator) => jsonEncode({
    'chapter': locator.chapter,
    'block': locator.block,
    'offset': locator.offset,
  });

  /// The comic reader's 0-based page index in [locator], or null when [locator]
  /// does not hold a valid comic page locator (`{"page": N}`).
  int? get comicPage {
    if (locator.isEmpty) return null;
    try {
      final json = jsonDecode(locator);
      if (json is! Map<String, dynamic>) return null;
      final page = json['page'];
      if (page is! int || page < 0) return null;
      return page;
    } on FormatException {
      return null;
    }
  }

  /// Encodes a 0-based comic page index as [comicPage] reads it.
  static String encodeComicPage(int page) => jsonEncode({'page': page});
}

/// One entry of `GET /api/v1/reading/recent`: a book the signed-in reader has
/// started and not finished, including plain-text files opened as books
/// (#4847, #4911).
@immutable
class RecentReading {
  /// Creates a recent reading entry.
  const RecentReading({
    required this.relPath,
    required this.name,
    this.deviceSerial = '',
    this.locator = '',
    this.progress = 0,
    this.finished = false,
    this.updatedAt,
  });

  /// Reads one object from `GET /api/v1/reading/recent`.
  factory RecentReading.fromJson(Map<String, dynamic> json) => RecentReading(
    deviceSerial: json['deviceSerial']?.toString() ?? '',
    relPath: (json['relPath']?.toString() ?? '').replaceAll(
      RegExp(r'^/+|/+$'),
      '',
    ),
    name: json['name']?.toString() ?? '',
    locator: json['locator']?.toString() ?? '',
    progress: ((json['progress'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
    finished: json['finished'] == true,
    updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? ''),
  );

  /// The drive the file is on; empty for the internal drive.
  final String deviceSerial;

  /// The file's path under its drive's files root.
  final String relPath;

  /// The file's base name.
  final String name;

  /// The reader's stored locator string.
  final String locator;

  /// Reading progress, 0 to 1.
  final double progress;

  /// Whether the reader marked the book finished.
  final bool finished;

  /// When the reader last saved a place in the book.
  final DateTime? updatedAt;
}
