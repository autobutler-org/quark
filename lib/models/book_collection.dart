/// One of the signed-in reader's book collections, from
/// `GET /api/v1/books/collections` (#4885, #4895): a shelf they made, such
/// as "Book club", with how many of its books they can read and one to show
/// as its cover.
class BookCollection {
  /// Describes the collection [id] called [name].
  const BookCollection({
    required this.id,
    required this.name,
    this.bookCount = 0,
    this.coverPath = '',
    this.coverSerial = '',
    this.coverVersion = '',
  });

  /// Reads one entry of the listing, or the collection a change answers
  /// with.
  factory BookCollection.fromJson(Map<String, dynamic> json) {
    final cover = json['cover'];
    return BookCollection(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: json['name']?.toString() ?? '',
      bookCount: (json['bookCount'] as num?)?.toInt() ?? 0,
      coverPath: cover is Map ? cover['relPath']?.toString() ?? '' : '',
      coverSerial: cover is Map ? cover['deviceSerial']?.toString() ?? '' : '',
      coverVersion: cover is Map ? cover['coverVersion']?.toString() ?? '' : '',
    );
  }

  /// The Quark's id for the collection.
  final int id;

  /// What the reader called it.
  final String name;

  /// How many of its books the reader can read.
  final int bookCount;

  /// The path of the book whose cover stands for the collection; empty when
  /// none of its books has a cover.
  final String coverPath;

  /// The drive [coverPath] is on; empty for the internal drive.
  final String coverSerial;

  /// Which picture the cover is when someone chose one (#5229); empty for the
  /// book's own.
  final String coverVersion;

  /// Whether one of its books has a cover to show.
  bool get hasCover => coverPath.isNotEmpty;
}
