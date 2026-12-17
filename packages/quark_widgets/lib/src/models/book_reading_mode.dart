/// How `QuarkBookView` lays out a book: one screen-sized page at a time, or
/// one continuous vertical scroll.
enum BookReadingMode {
  /// Cut into screen-sized pages and turned one at a time, as on an e-reader.
  paged,

  /// Chapters laid out end to end in one continuous vertical scroll.
  scrolling,
}
