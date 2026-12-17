/// Tuning for the book reader at `/read/<path>` (#4842).
abstract final class BookReaderConfig {
  /// How long the reader rests on a place before it is saved to the Quark,
  /// so scrolling through a chapter is one save rather than dozens. Closing
  /// the book saves at once.
  static const Duration saveDelay = Duration(seconds: 3);

  /// The most chapters kept loaded besides the ones on or next to the
  /// screen, so scrolling back a little does not fetch again while a long
  /// book still costs what a few chapters cost.
  static const int keptChapters = 6;

  /// The most bytes of one chapter's block stream the reader reads. The
  /// Quark stops a chapter at 16 MiB, so anything past this is not that
  /// stream and is refused rather than held.
  static const int maxChapterBytes = 17 * 1024 * 1024;

  /// How far, in characters, the reader reads on from where a jump landed
  /// before the way back is forgotten: about three pages of a paperback.
  static const int readOnCharacters = 5000;

  /// The most jumps remembered for going back, so a long session of
  /// following links does not grow without bound.
  static const int keptJumps = 20;
}
