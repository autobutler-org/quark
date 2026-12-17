import 'dart:convert';

import 'package:flutter/foundation.dart';

/// The PDF reader's place in a PDF (#4902): the [page] showing at the top of
/// the screen and how far down that page the screen starts, [offset].
///
/// The Quark keeps it as an opaque reading-state locator, spelled
/// `{"page":12,"y":0.4}` by [encode] and read back by [parse].
@immutable
class PdfLocator {
  /// Creates the place [offset] (0 to 1) down page [page], counted from 1.
  const PdfLocator({required this.page, this.offset = 0});

  /// The page, counted from 1.
  final int page;

  /// How far down [page] the screen starts, 0 at its top and 1 at its foot.
  final double offset;

  /// Reads [locator], or null when it holds no PDF place: empty, another
  /// reader's spelling, or damaged.
  static PdfLocator? parse(String locator) {
    if (locator.isEmpty) return null;
    try {
      final json = jsonDecode(locator);
      if (json is! Map<String, dynamic>) return null;
      final page = json['page'];
      final offset = json['y'] ?? 0;
      if (page is! int || page < 1 || offset is! num) return null;
      return PdfLocator(page: page, offset: offset.toDouble().clamp(0.0, 1.0));
    } on FormatException {
      return null;
    }
  }

  /// This place as the locator [parse] reads, the offset rounded to a
  /// thousandth of the page.
  String encode() =>
      jsonEncode({'page': page, 'y': (offset * 1000).round() / 1000});

  @override
  bool operator ==(Object other) =>
      other is PdfLocator && other.page == page && other.offset == offset;

  @override
  int get hashCode => Object.hash(page, offset);

  @override
  String toString() => 'PdfLocator(page: $page, offset: $offset)';
}
