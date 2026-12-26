/// One book the reader has bookmarked, highlighted or written a note in, as
/// `GET /api/v1/reading/annotations/books` lists it (#5454): where the book
/// is, what the library calls it, and how many marks of each sort it holds.
class MarkedBook {
  /// Describes the marks in the book at [relPath].
  const MarkedBook({
    required this.relPath,
    this.deviceSerial = '',
    this.name = '',
    this.title = '',
    this.bookmarks = 0,
    this.highlights = 0,
    this.notes = 0,
    this.lastMarkedAt,
  });

  /// Parses one element of the listing.
  factory MarkedBook.fromJson(Map<String, dynamic> json) => MarkedBook(
    relPath: json['relPath'] as String? ?? '',
    deviceSerial: json['deviceSerial'] as String? ?? '',
    name: json['name'] as String? ?? '',
    title: json['title'] as String? ?? '',
    bookmarks: (json['bookmarks'] as num?)?.toInt() ?? 0,
    highlights: (json['highlights'] as num?)?.toInt() ?? 0,
    notes: (json['notes'] as num?)?.toInt() ?? 0,
    lastMarkedAt: DateTime.tryParse(json['lastMarkedAt'] as String? ?? ''),
  );

  /// The book's files-relative path.
  final String relPath;

  /// The drive the book is on, empty for the internal drive.
  final String deviceSerial;

  /// The book's file name.
  final String name;

  /// The book's title in the library, empty when it has none there.
  final String title;

  /// How many pages the reader bookmarked.
  final int bookmarks;

  /// How many passages the reader highlighted.
  final int highlights;

  /// How many of those marks carry a note.
  final int notes;

  /// When a mark in the book was last made or changed.
  final DateTime? lastMarkedAt;

  /// Names the book as `Book.key` does, so the two can be matched.
  String get key => deviceSerial.isEmpty ? relPath : '${deviceSerial}_$relPath';

  /// Whether the book is a PDF, which opens in the PDF viewer rather than
  /// the book reader.
  bool get isPdf => name.toLowerCase().endsWith('.pdf');

  /// The counts in words, the ones at zero left out: "12 highlights · 3
  /// notes · 1 bookmark".
  String get summary => [
    _count(highlights, 'highlight'),
    _count(notes, 'note'),
    _count(bookmarks, 'bookmark'),
  ].where((part) => part.isNotEmpty).join(' · ');

  static String _count(int n, String noun) =>
      n == 0 ? '' : '$n $noun${n == 1 ? '' : 's'}';
}
