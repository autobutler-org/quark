import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One page of results from `GET /api/v0/books/search` (#4874, #4876): the
/// matches found so far and an optional [nextCursor] to continue scanning the
/// rest of the book.
@immutable
class BookSearchPage {
  /// Creates a page of search results.
  const BookSearchPage({required this.hits, this.nextCursor});

  /// Parses the JSON body returned by `GET /api/v0/books/search`.
  factory BookSearchPage.fromJson(Map<String, dynamic> json) {
    final rawHits = json['hits'];
    final hits = <BookSearchHit>[];
    if (rawHits is List) {
      for (final item in rawHits) {
        if (item is! Map<String, dynamic>) continue;
        final loc = item['locator'];
        final spine = loc is Map<String, dynamic>
            ? math.max(0, (loc['spine'] as num?)?.toInt() ?? 0)
            : 0;
        final block = loc is Map<String, dynamic>
            ? math.max(0, (loc['block'] as num?)?.toInt() ?? 0)
            : 0;
        final offset = loc is Map<String, dynamic>
            ? math.max(0, (loc['offset'] as num?)?.toInt() ?? 0)
            : 0;
        final length = math.max(0, (item['length'] as num?)?.toInt() ?? 0);
        final chapter = (item['chapter'] as String? ?? '').trim();
        final snippet = item['snippet'] as String? ?? '';
        final matchStart = math.max(
          0,
          (item['matchStart'] as num?)?.toInt() ?? 0,
        );
        final matchEnd = math.max(
          matchStart,
          (item['matchEnd'] as num?)?.toInt() ?? matchStart,
        );
        hits.add(
          BookSearchHit(
            locator: BookLocator(chapter: spine, block: block, offset: offset),
            length: length,
            chapter: chapter,
            snippet: snippet,
            matchStart: matchStart,
            matchEnd: matchEnd,
          ),
        );
      }
    }
    final rawCursor = json['nextCursor'];
    final cursor = rawCursor is String && rawCursor.isNotEmpty
        ? rawCursor
        : null;
    return BookSearchPage(hits: hits, nextCursor: cursor);
  }

  /// Matches on this page, in reading order.
  final List<BookSearchHit> hits;

  /// Cursor for requesting the next page, or null once the whole book has been
  /// searched.
  final String? nextCursor;
}
