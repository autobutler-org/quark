import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart' show BookLocator;

/// The signed-in reader's place in one book, as `GET` and `PUT
/// /api/v0/reading` carry it (#4847).
///
/// The Quark keeps [locator] as an opaque string. The EPUB reader spells it
/// as JSON, `{"chapter":3,"block":12,"offset":40}`: see [bookLocator] and
/// [encodeBookLocator].
@immutable
class ReadingState {
  /// Creates a state; the defaults are a book never opened.
  const ReadingState({
    this.locator = '',
    this.progress = 0,
    this.finished = false,
  });

  /// Reads the body of `GET` or `PUT /api/v0/reading`.
  factory ReadingState.fromJson(Map<String, dynamic> json) => ReadingState(
    locator: json['locator'] as String? ?? '',
    progress: ((json['progress'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
    finished: json['finished'] as bool? ?? false,
  );

  /// The reader's own spelling of the place; empty when none was saved.
  final String locator;

  /// How far through the book the place is, 0 to 1.
  final double progress;

  /// Whether the reader has marked the book finished.
  final bool finished;

  /// The EPUB reader's place in [locator], or null when it holds none this
  /// reader can read: empty, another reader's spelling, or damaged.
  BookLocator? get bookLocator {
    if (locator.isEmpty) return null;
    try {
      final json = jsonDecode(locator);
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

  /// [locator] spelled as [bookLocator] reads it.
  static String encodeBookLocator(BookLocator locator) => jsonEncode({
    'chapter': locator.chapter,
    'block': locator.block,
    'offset': locator.offset,
  });
}
