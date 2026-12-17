/// Outcome of advancing a scrolling `QuarkBookView` by a pixel delta (#4915).
enum BookScrollStepStatus {
  /// Scrolled forward without reaching a chapter or book boundary.
  scrolled,

  /// Crossed into the next chapter while scrolling forward.
  reachedChapterEnd,

  /// Reached the bottom of the final chapter of the book.
  reachedBookEnd,
}
