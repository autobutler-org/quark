/// How the Books page lays out the books: a grid of covers, or a list.
enum BookView {
  /// Covers in a grid, the default.
  grid('grid'),

  /// One row per book.
  list('list');

  const BookView(this.id);

  /// The view's name in the bar toggle's keys and in what the device stores.
  final String id;

  /// The view called [id], or null for an unknown one.
  static BookView? parse(String? id) {
    for (final v in values) {
      if (v.id == id) return v;
    }
    return null;
  }
}
