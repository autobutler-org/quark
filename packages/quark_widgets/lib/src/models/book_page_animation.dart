/// How `QuarkBookView` moves from one page to the next in paged mode (#4864).
///
/// Under reduced motion every choice behaves as [none].
enum BookPageAnimation {
  /// The page slides sideways and follows a finger while it swipes.
  slide,

  /// The old page fades out as the new one fades in.
  fade,

  /// The new page appears at once.
  none,
}
