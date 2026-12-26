import 'package:quark_widgets/quark_widgets.dart' show BookEditValue;

/// A book's title, authors and series as they read, any correction applied,
/// beside what the book itself says, from `/api/v1/books/edits` (#5228), and
/// the cover it is shown with (#5229).
class BookEdit {
  /// The details [current], and the book's [own].
  const BookEdit({
    required this.current,
    required this.own,
    this.hasCover = false,
    this.coverVersion = '',
  });

  /// Reads the endpoint's answer.
  factory BookEdit.fromJson(Map<String, dynamic> json) {
    final own = json['own'];
    return BookEdit(
      current: _details(json),
      own: _details(own is Map<String, dynamic> ? own : const {}),
      hasCover: json['hasCover'] == true,
      coverVersion: json['coverVersion']?.toString() ?? '',
    );
  }

  /// The details as everyone sees them.
  final BookEditValue current;

  /// The details the book gives itself.
  final BookEditValue own;

  /// Whether the book has a cover, its own or a chosen one.
  final bool hasCover;

  /// Which picture someone chose as the cover; empty for the book's own.
  final String coverVersion;

  static BookEditValue _details(Map<String, dynamic> json) => BookEditValue(
    title: json['title']?.toString() ?? '',
    authors: [
      for (final a in (json['authors'] as List?) ?? const [])
        if (a.toString().isNotEmpty) a.toString(),
    ],
    series: json['series']?.toString() ?? '',
    seriesNumber: (json['seriesIndex'] as num?)?.toDouble() ?? 0,
  );
}
