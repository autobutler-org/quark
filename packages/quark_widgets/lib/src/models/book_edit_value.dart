import 'package:flutter/foundation.dart';

/// The details of a book that `QuarkBookEditDialog` lets a person correct:
/// its title, its authors in order, its series and its number there.
@immutable
class BookEditValue {
  /// The details of the book called [title].
  const BookEditValue({
    this.title = '',
    this.authors = const [],
    this.series = '',
    this.seriesNumber = 0,
  });

  /// The book's title.
  final String title;

  /// Its authors, in the book's order.
  final List<String> authors;

  /// The series it belongs to; empty for none.
  final String series;

  /// Its number in [series]; 0 for none.
  final double seriesNumber;

  /// [seriesNumber] as a person writes it: "2" or "2.5", empty for none.
  String get seriesNumberText => seriesNumber == 0
      ? ''
      : seriesNumber == seriesNumber.roundToDouble()
      ? seriesNumber.toStringAsFixed(0)
      : '$seriesNumber';

  @override
  bool operator ==(Object other) =>
      other is BookEditValue &&
      other.title == title &&
      listEquals(other.authors, authors) &&
      other.series == series &&
      other.seriesNumber == seriesNumber;

  @override
  int get hashCode =>
      Object.hash(title, Object.hashAll(authors), series, seriesNumber);
}
