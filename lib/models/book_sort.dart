/// The orders the Books page offers, each with the `sort` value
/// `GET /api/v1/books` takes and the words its menu shows.
enum BookSort {
  /// The book last read first, then the newest added.
  recent('recent', 'Recently read'),

  /// By title, A to Z.
  title('title', 'Title'),

  /// By author, A to Z.
  author('author', 'Author'),

  /// The newest added first.
  added('added', 'Recently added');

  const BookSort(this.id, this.label);

  /// The API's name for the order, also what the device stores.
  final String id;

  /// The menu's words for it.
  final String label;

  /// The order called [id], or null for an unknown one.
  static BookSort? parse(String? id) {
    for (final s in values) {
      if (s.id == id) return s;
    }
    return null;
  }
}
