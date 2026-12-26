import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Metadata for a single page inside a CBZ comic, from `GET /api/v1/books/comic`
/// (#4909).
@immutable
class ComicPageInfo {
  /// Describes page [index] in natural reading order.
  const ComicPageInfo({
    required this.index,
    required this.name,
    required this.mediaType,
    required this.size,
  });

  /// Reads one page entry from `GET /api/v1/books/comic`.
  factory ComicPageInfo.fromJson(Map<String, dynamic> json) => ComicPageInfo(
    index: math.max(0, (json['index'] as num?)?.toInt() ?? 0),
    name: json['name']?.toString() ?? '',
    mediaType: json['mediaType']?.toString() ?? '',
    size: math.max(0, (json['size'] as num?)?.toInt() ?? 0),
  );

  /// Zero-based page index in natural reading order.
  final int index;

  /// Base file name of the page image inside the archive.
  final String name;

  /// Raster MIME type served for this page.
  final String mediaType;

  /// Declared uncompressed size in bytes.
  final int size;
}

/// What the comic reader needs to know about a CBZ archive before rendering
/// pages: its ComicInfo.xml metadata, natural-ordered pages, reading direction,
/// and per-page byte limit (#4909).
@immutable
class ComicManifest {
  /// Creates a comic manifest.
  const ComicManifest({
    required this.title,
    required this.pages,
    this.series = '',
    this.seriesIndex = 0,
    this.authors = const [],
    this.rightToLeft = false,
    this.maxPageBytes = defaultMaxPageBytes,
  });

  /// Default per-page byte limit (32 MiB) when the server omits `maxPageBytes`.
  static const int defaultMaxPageBytes = 32 * 1024 * 1024;

  /// Reads the body of `GET /api/v1/books/comic`.
  factory ComicManifest.fromJson(Map<String, dynamic> json) {
    final metadata = json['metadata'];
    final metaMap = metadata is Map<String, dynamic>
        ? metadata
        : const <String, dynamic>{};
    final rawPages = json['pages'];
    final rawMax = (json['maxPageBytes'] as num?)?.toInt() ?? 0;
    return ComicManifest(
      title: (metaMap['title'] as String? ?? '').trim(),
      series: (metaMap['series'] as String? ?? '').trim(),
      seriesIndex: (metaMap['seriesIndex'] as num?)?.toDouble() ?? 0,
      authors: [
        for (final a in (metaMap['authors'] as List?) ?? const <Object?>[])
          if (a.toString().isNotEmpty) a.toString(),
      ],
      pages: [
        for (final item in rawPages is List ? rawPages : const <Object?>[])
          if (item is Map<String, dynamic>) ComicPageInfo.fromJson(item),
      ],
      rightToLeft: json['rightToLeft'] == true,
      maxPageBytes: rawMax > 0 ? rawMax : defaultMaxPageBytes,
    );
  }

  /// Comic title from ComicInfo.xml; empty when absent.
  final String title;

  /// Series name from ComicInfo.xml; empty when absent.
  final String series;

  /// Issue number within [series]; 0 when absent.
  final double seriesIndex;

  /// Writers from ComicInfo.xml.
  final List<String> authors;

  /// Natural-ordered raster image pages.
  final List<ComicPageInfo> pages;

  /// Whether ComicInfo.xml specifies right-to-left (Manga) reading order.
  final bool rightToLeft;

  /// Maximum allowed image byte size per page.
  final int maxPageBytes;

  /// Total number of pages.
  int get pageCount => pages.length;
}
