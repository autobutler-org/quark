/// Tuning values for the Books page (#4892), and what it adds as a book
/// (#4900).
class BooksConfig {
  const BooksConfig._();

  /// How long typing has to pause before the search goes to the Quark, so a
  /// word typed quickly is one request rather than one per letter.
  static const Duration searchDebounce = Duration(milliseconds: 300);

  /// The largest picture the Quark takes as a book's cover (#5229).
  static const int maxCoverBytes = 10 * 1024 * 1024;

  /// The folder that books added from the Books page go into: at the top of
  /// a drive for an admin, and in the account's home, `users/<name>`, for
  /// anyone else, who may write nowhere above it (#5130). Made the first time
  /// a book is added there.
  static const String folderName = 'Books';

  /// The file extensions the Quark lists as books, lowercase and without the
  /// dot: the single-file formats `internal/books` reads, and the `format` the
  /// listing filters on. The file picker offers only these, and Add books turns
  /// away any other file.
  static const List<String> extensions = [
    'epub',
    'pdf',
    'mobi',
    'azw3',
    'azw',
    'cbz',
    'cbr',
    'cb7',
    'cbt',
    'm4b',
  ];

  /// Whether [fileName] ends in one of [extensions], in any case.
  static bool isBook(String fileName) {
    final dot = fileName.lastIndexOf('.');
    return dot >= 0 &&
        extensions.contains(fileName.substring(dot + 1).toLowerCase());
  }
}
