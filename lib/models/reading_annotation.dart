import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show BookHighlightColor, BookLocator, BookLocatorRange;

/// Whether a stored reading annotation is a page bookmark or a passage
/// highlight (#4868, #4870). A note is a field on either, not a separate kind.
enum ReadingAnnotationKind {
  bookmark,
  highlight;

  /// Parses the backend's wire string (`bookmark` or `highlight`).
  static ReadingAnnotationKind? parse(String? raw) => values.asNameMap()[raw];
}

/// Generates a random RFC 4122 version 4 UUID string accepted by the Quark's
/// annotation endpoints (`PUT /api/v0/reading/annotations/{id}`).
String generateAnnotationId([Random? random]) {
  final rng = random ?? Random.secure();
  final bytes = [for (var i = 0; i < 16; i++) rng.nextInt(256)];
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  String hex(int from, int to) => [
    for (var i = from; i < to; i++) bytes[i].toRadixString(16).padLeft(2, '0'),
  ].join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}

/// Truncates [text] to at most [maxRunes] Unicode scalar values so payloads
/// stay within the backend's rune limits without splitting a surrogate pair.
String clampAnnotationRunes(String text, int maxRunes) {
  final runes = text.runes;
  if (runes.length <= maxRunes) return text;
  return String.fromCharCodes(runes.take(maxRunes));
}

/// One account's bookmark or highlight in a book, with its optional note, as
/// `/api/v0/reading/annotations` stores it (#4868, #4870).
@immutable
class ReadingAnnotation {
  /// Maximum characters stored for an excerpt (matches `reading.MaxExcerptChars`).
  static const int maxExcerptChars = 1000;

  /// Maximum characters stored for a note (matches `reading.MaxNoteChars`).
  static const int maxNoteChars = 10000;

  /// Creates an annotation record.
  const ReadingAnnotation({
    required this.id,
    required this.relPath,
    required this.kind,
    required this.startLocator,
    this.deviceSerial = '',
    this.endLocator = '',
    this.progress = 0,
    this.excerpt = '',
    this.note = '',
    this.color = BookHighlightColor.yellow,
    this.createdAt,
    this.updatedAt,
  });

  /// Parses one element from `GET /api/v0/reading/annotations` or the body of
  /// `PUT /api/v0/reading/annotations/{id}`.
  factory ReadingAnnotation.fromJson(Map<String, dynamic> json) =>
      ReadingAnnotation(
        id: json['id'] as String? ?? '',
        deviceSerial: json['deviceSerial'] as String? ?? '',
        relPath: json['relPath'] as String? ?? '',
        kind:
            ReadingAnnotationKind.parse(json['kind'] as String?) ??
            ReadingAnnotationKind.highlight,
        startLocator: json['startLocator'] as String? ?? '',
        endLocator: json['endLocator'] as String? ?? '',
        progress: ((json['progress'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
        excerpt: json['excerpt'] as String? ?? '',
        note: json['note'] as String? ?? '',
        color: BookHighlightColor.parse(json['color'] as String?),
        createdAt: _parseTime(json['createdAt']),
        updatedAt: _parseTime(json['updatedAt']),
      );

  static DateTime? _parseTime(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null;

  /// Client-generated UUID identifying this annotation.
  final String id;

  /// Drive serial number, empty for the internal drive.
  final String deviceSerial;

  /// Files-relative path of the book.
  final String relPath;

  /// Whether this mark is a page bookmark or a passage highlight.
  final ReadingAnnotationKind kind;

  /// Reader-encoded starting locator (JSON `BookLocator`).
  final String startLocator;

  /// Reader-encoded ending locator for a highlight; empty for a bookmark.
  final String endLocator;

  /// Reading progress where the mark starts, from 0 to 1.
  final double progress;

  /// Plain text excerpt covered by the mark, capped at [maxExcerptChars].
  final String excerpt;

  /// Reader note attached to the mark, capped at [maxNoteChars].
  final String note;

  /// Highlight color (`yellow`, `green`, `blue`, or `pink`).
  final BookHighlightColor color;

  /// When the mark was created (UTC), once stored by the Quark.
  final DateTime? createdAt;

  /// When the mark was last updated (UTC), once stored by the Quark.
  final DateTime? updatedAt;

  /// Decoded start [BookLocator], or null if unreadable.
  BookLocator? get startBookLocator =>
      ReadingState.decodeBookLocator(startLocator);

  /// Decoded end [BookLocator], or null if empty or unreadable.
  BookLocator? get endBookLocator => ReadingState.decodeBookLocator(endLocator);

  /// Decoded [BookLocatorRange] for a highlight, or null if either endpoint is
  /// unreadable or inverted.
  BookLocatorRange? get bookLocatorRange {
    final start = startBookLocator;
    final end = endBookLocator;
    if (start == null || end == null || start.compareTo(end) >= 0) return null;
    return BookLocatorRange(start: start, end: end);
  }

  /// Request body for `PUT /api/v0/reading/annotations/{id}`.
  Map<String, Object> toUpsertJson() => {
    'relPath': relPath,
    'deviceSerial': deviceSerial,
    'kind': kind.name,
    'startLocator': startLocator,
    'endLocator': endLocator,
    'progress': progress.clamp(0.0, 1.0),
    'excerpt': clampAnnotationRunes(excerpt, maxExcerptChars),
    'note': clampAnnotationRunes(note, maxNoteChars),
    'color': color.name,
  };

  /// A copy with the given fields replaced.
  ReadingAnnotation copyWith({
    String? startLocator,
    String? endLocator,
    double? progress,
    String? excerpt,
    String? note,
    BookHighlightColor? color,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) => ReadingAnnotation(
    id: id,
    deviceSerial: deviceSerial,
    relPath: relPath,
    kind: kind,
    startLocator: startLocator ?? this.startLocator,
    endLocator: endLocator ?? this.endLocator,
    progress: progress ?? this.progress,
    excerpt: excerpt ?? this.excerpt,
    note: note ?? this.note,
    color: color ?? this.color,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  @override
  bool operator ==(Object other) =>
      other is ReadingAnnotation &&
      other.id == id &&
      other.deviceSerial == deviceSerial &&
      other.relPath == relPath &&
      other.kind == kind &&
      other.startLocator == startLocator &&
      other.endLocator == endLocator &&
      other.progress == progress &&
      other.excerpt == excerpt &&
      other.note == note &&
      other.color == color &&
      other.createdAt == createdAt &&
      other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(
    id,
    deviceSerial,
    relPath,
    kind,
    startLocator,
    endLocator,
    progress,
    excerpt,
    note,
    color,
    createdAt,
    updatedAt,
  );
}
