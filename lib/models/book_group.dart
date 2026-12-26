/// Whether a [BookGroup] is an author or a series.
enum BookGroupKind { author, series }

/// One author or one series in the library, from `GET /api/v1/books/authors`
/// or `GET /api/v1/books/series` (#4886, #4893): its name, how many of its
/// books the reader can read, and one of them to show as its cover.
class BookGroup {
  /// Describes the author or series called [name].
  const BookGroup({
    required this.name,
    this.bookCount = 0,
    this.coverPath = '',
    this.coverSerial = '',
    this.coverVersion = '',
  });

  /// Reads one entry of either listing.
  factory BookGroup.fromJson(Map<String, dynamic> json) {
    final cover = json['cover'];
    return BookGroup(
      name: json['name']?.toString() ?? '',
      bookCount: (json['bookCount'] as num?)?.toInt() ?? 0,
      coverPath: cover is Map ? cover['relPath']?.toString() ?? '' : '',
      coverSerial: cover is Map ? cover['deviceSerial']?.toString() ?? '' : '',
      coverVersion: cover is Map ? cover['coverVersion']?.toString() ?? '' : '',
    );
  }

  /// The author's or the series' name; empty for the books that name no
  /// author, which the page calls "Unknown author".
  final String name;

  /// How many of its books the reader can read.
  final int bookCount;

  /// The path of the book whose cover stands for it; empty when none of its
  /// books has a cover.
  final String coverPath;

  /// The drive [coverPath] is on; empty for the internal drive.
  final String coverSerial;

  /// Which picture the cover is when someone chose one (#5229); empty for the
  /// book's own.
  final String coverVersion;

  /// Whether one of its books has a cover to show.
  bool get hasCover => coverPath.isNotEmpty;
}
