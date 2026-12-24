import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Why the reader cannot show a book's pages, as `GET /api/v0/books/manifest`
/// names it in `unreadable.code` and a refused chapter in its 422's `code`.
enum BookRefusalCode {
  /// Locked by the store it was bought from (DRM).
  protected,

  /// Laid out as fixed pages, which the reader does not draw yet.
  fixedLayout,

  /// Not a readable EPUB: damaged, truncated, or not a zip.
  malformed,

  /// A book, or a part of one, past what the Quark will read.
  tooLarge;

  /// The code the Quark sent, or null for one this app does not know.
  static BookRefusalCode? parse(Object? code) {
    for (final value in values) {
      if (value.name == code) return value;
    }
    return null;
  }
}

/// What the reader needs to know about an EPUB before its first page: its
/// title, authors, the size of each chapter in reading order, its table of
/// contents, and whether it can be shown at all (#4839, #4842, #4846, #4871).
@immutable
class BookManifest {
  /// Creates a manifest; [chapterSizes] has one entry per spine item.
  const BookManifest({
    required this.title,
    required this.chapterSizes,
    this.authors = const [],
    this.language = '',
    this.contents = const [],
    this.unreadable,
  });

  /// Reads the body of `GET /api/v0/books/manifest`.
  factory BookManifest.fromJson(Map<String, dynamic> json) {
    final metadata = json['metadata'];
    final spine = json['spine'];
    final unreadable = json['unreadable'];
    final contents = json['contents'];
    return BookManifest(
      title: metadata is Map<String, dynamic>
          ? (metadata['title'] as String? ?? '').trim()
          : '',
      authors: metadata is Map<String, dynamic>
          ? _authors(metadata['authors'])
          : const [],
      language: metadata is Map<String, dynamic>
          ? (metadata['language'] as String? ?? '').trim()
          : '',
      chapterSizes: [
        for (final item in spine is List ? spine : const <Object?>[])
          if (item is Map<String, dynamic>)
            math.max(0, (item['size'] as num?)?.toInt() ?? 0),
      ],
      contents: _contents(contents),
      unreadable: unreadable is Map<String, dynamic>
          // An unknown code still means the pages cannot be shown.
          ? BookRefusalCode.parse(unreadable['code']) ??
                BookRefusalCode.malformed
          : null,
    );
  }

  /// The book's own title; empty when it names none.
  final String title;

  /// The book's authors from its metadata; empty when it names none.
  final List<String> authors;

  /// The book's BCP-47 or ISO-639 language tag from its metadata (e.g.
  /// `en-US`, `de`); empty when the book carries none (#4836, #4858, #4879).
  final String language;

  /// Each chapter's uncompressed size in bytes, in reading order. The
  /// reader's progress through the book is measured in these.
  final List<int> chapterSizes;

  /// The book's table of contents; empty when it has none.
  final List<BookContentsEntry> contents;

  /// Why the pages cannot be shown, or null when they can.
  final BookRefusalCode? unreadable;

  /// The number of chapters in reading order.
  int get chapterCount => chapterSizes.length;

  /// Reads `metadata.authors`: each element's trimmed `name`, dropping blanks.
  static List<String> _authors(Object? json) => [
    for (final item in json is List ? json : const <Object?>[])
      if (switch (item) {
            {'name': final String name} => name.trim(),
            final String name => name.trim(),
            _ => '',
          }
          case final name when name.isNotEmpty)
        name,
  ];

  /// Reads the manifest's `contents`: each entry's title, the spine index it
  /// points at (-1 for none), the fragment inside it, and its children.
  static List<BookContentsEntry> _contents(Object? json) => [
    for (final item in json is List ? json : const <Object?>[])
      if (item is Map<String, dynamic>)
        BookContentsEntry(
          title: (item['title'] as String? ?? '').trim(),
          chapter: (item['spine'] as num?)?.toInt() ?? -1,
          anchor: item['fragment'] as String? ?? '',
          children: _contents(item['children']),
        ),
  ];
}
