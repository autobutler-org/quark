/// What `GET /api/v1/books/details` says about one book past the listing
/// (#4896): what the book says about its publication, its description, and
/// when the signed-in reader started and finished it.
///
/// An empty text, a zero page count and a null date each mean the book or
/// the reader has none.
class BookDetails {
  /// Details with every field given.
  const BookDetails({
    this.language = '',
    this.publisher = '',
    this.published = '',
    this.description = '',
    this.pageCount = 0,
    this.startedAt,
    this.finishedAt,
    this.canEdit = false,
  });

  /// Reads the endpoint's answer.
  factory BookDetails.fromJson(Map<String, dynamic> json) => BookDetails(
    language: json['language']?.toString() ?? '',
    publisher: json['publisher']?.toString() ?? '',
    published: json['published']?.toString() ?? '',
    description: json['description']?.toString() ?? '',
    pageCount: (json['pageCount'] as num?)?.toInt() ?? 0,
    startedAt: DateTime.tryParse(json['startedAt']?.toString() ?? ''),
    finishedAt: DateTime.tryParse(json['finishedAt']?.toString() ?? ''),
    canEdit: json['canEdit'] == true,
  );

  /// The language the book is written in, a BCP 47 tag such as `en`.
  final String language;

  /// Who published it.
  final String publisher;

  /// When, as the book writes it: "1971" or "1971-09-01".
  final String published;

  /// What it is about, in plain text: the Quark removes any markup, and the
  /// app never reads it as markup. Paragraphs are apart by a blank line.
  final String description;

  /// A PDF's number of pages.
  final int pageCount;

  /// When the reader first opened it.
  final DateTime? startedAt;

  /// When the reader finished it.
  final DateTime? finishedAt;

  /// Whether the signed-in reader can correct the book's details (#5228).
  final bool canEdit;
}
