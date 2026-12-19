import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' show Rect;
import 'package:quark/models/pdf_locator.dart';

/// One end of a PDF highlight (#4906): the [page], the character [offset]
/// into pdfrx's text for that page, and on the start, the [rects] to draw.
///
/// The Quark keeps it as an opaque annotation locator, spelled
/// `{"page":3,"char":120,"rects":[[l,t,r,b],…]}` by [encode] and read back by
/// [parse]. Each rectangle is a fraction of the page, 0 to 1 from its top
/// left as the page shows, so it lands on the same words at any zoom, layout
/// or margin trim. [PdfLocator.parse] reads the same string as its page, so a
/// jump to a highlight needs nothing new.
@immutable
class PdfTextLocator implements Comparable<PdfTextLocator> {
  /// Creates the place [offset] characters into page [page], counted from 1.
  const PdfTextLocator({
    required this.page,
    required this.offset,
    this.rects = const [],
  });

  /// The most bytes the Quark keeps of a locator (`reading.MaxLocatorBytes`).
  static const int maxBytes = 512;

  /// The page, counted from 1.
  final int page;

  /// The character offset into pdfrx's `PdfPageText.fullText` for [page].
  final int offset;

  /// The highlighted lines, as fractions of the page; empty on an end.
  final List<Rect> rects;

  /// The reader's place at the highlight's first line.
  PdfLocator get place =>
      PdfLocator(page: page, offset: rects.isEmpty ? 0 : rects.first.top);

  /// Reads [raw], or null when it holds no PDF text place.
  static PdfTextLocator? parse(String raw) {
    if (raw.isEmpty) return null;
    try {
      final json = jsonDecode(raw);
      if (json is! Map<String, dynamic>) return null;
      final page = json['page'];
      final offset = json['char'];
      if (page is! int || page < 1 || offset is! int || offset < 0) {
        return null;
      }
      final rects = <Rect>[
        for (final r in json['rects'] as List? ?? const [])
          if (r is List && r.length == 4 && r.every((v) => v is num))
            Rect.fromLTRB(
              (r[0] as num).toDouble(),
              (r[1] as num).toDouble(),
              (r[2] as num).toDouble(),
              (r[3] as num).toDouble(),
            ),
      ];
      return PdfTextLocator(page: page, offset: offset, rects: rects);
    } on FormatException {
      return null;
    }
  }

  /// This place as the locator [parse] reads, within [maxBytes]: lines that
  /// do not fit fold, from the last, into one block covering them.
  String encode() {
    var lines = rects;
    String spell() => jsonEncode({
      'page': page,
      'char': offset,
      if (lines.isNotEmpty)
        'rects': [
          for (final r in lines)
            [_round(r.left), _round(r.top), _round(r.right), _round(r.bottom)],
        ],
    });
    var encoded = spell();
    while (utf8.encode(encoded).length > maxBytes && lines.length > 1) {
      lines = [
        ...lines.take(lines.length - 2),
        lines[lines.length - 2].expandToInclude(lines.last),
      ];
      encoded = spell();
    }
    return encoded;
  }

  static double _round(double v) => (v * 10000).round() / 10000;

  @override
  int compareTo(PdfTextLocator other) =>
      page != other.page ? page - other.page : offset - other.offset;

  @override
  bool operator ==(Object other) =>
      other is PdfTextLocator &&
      other.page == page &&
      other.offset == offset &&
      listEquals(other.rects, rects);

  @override
  int get hashCode => Object.hash(page, offset, Object.hashAll(rects));

  @override
  String toString() =>
      'PdfTextLocator(page: $page, offset: $offset, rects: $rects)';
}

/// Joins [rects] that sit on one line, as pdfrx hands a selection back word
/// by word, so a highlight stores a rectangle a line.
List<Rect> mergePdfLineRects(List<Rect> rects) {
  final lines = <Rect>[];
  for (final rect in rects) {
    final last = lines.lastOrNull;
    if (last != null) {
      final overlap =
          math.min(last.bottom, rect.bottom) - math.max(last.top, rect.top);
      if (overlap >= math.min(last.height, rect.height) / 2) {
        lines[lines.length - 1] = last.expandToInclude(rect);
        continue;
      }
    }
    lines.add(rect);
  }
  return lines;
}
