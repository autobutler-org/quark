/// Tuning values for the Books page (#4892).
class BooksConfig {
  const BooksConfig._();

  /// How long typing has to pause before the search goes to the Quark, so a
  /// word typed quickly is one request rather than one per letter.
  static const Duration searchDebounce = Duration(milliseconds: 300);
}
