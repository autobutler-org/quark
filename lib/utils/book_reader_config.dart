/// Tuning for the book reader at `/read/<path>` (#4842, #4849).
abstract final class BookReaderConfig {
  /// How long the reader rests on a place before it is saved to the Quark,
  /// so scrolling through a chapter is one save rather than dozens. Closing
  /// the book or sending the app to the background saves at once.
  static const Duration saveDelay = Duration(seconds: 3);

  /// The first wait before retrying a reading-place save that failed, such as
  /// when the connection dropped. Each consecutive failure doubles the wait
  /// up to [saveRetryCap].
  static const Duration saveRetryBase = Duration(seconds: 5);

  /// The longest wait between automatic retries of an unsynced reading place.
  static const Duration saveRetryCap = Duration(minutes: 2);

  /// The most UTF-8 bytes of a device name sent to `PUT /api/v0/reading`,
  /// matching the server's `reading.MaxDeviceNameBytes`.
  static const int maxDeviceNameBytes = 128;

  /// The most books kept in the device-local reading-place cache across
  /// accounts; unsynced places are always retained.
  static const int maxCachedPlaces = 500;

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

  /// How long typing pauses before an in-book search request goes out (#4876).
  static const Duration searchDebounce = Duration(milliseconds: 300);

  /// Shortest query `GET /api/v0/books/search` accepts (in characters).
  static const int minSearchQuery = 2;

  /// Longest query `GET /api/v0/books/search` accepts (in characters).
  static const int maxSearchQuery = 100;

  /// How long to wait before automatically retrying a failed annotation save or
  /// delete (#4870).
  static const Duration annotationRetryDelay = Duration(milliseconds: 500);

  /// How many automatic retries run after a failed annotation save or delete
  /// before rolling back and telling the reader.
  static const int annotationRetryAttempts = 2;

  /// Fixed character count treated as one page in scrolling mode, so the total
  /// page count stays steady as the reader scrolls (#4851).
  static const int charactersPerScrollPage = 1500;

  /// Average adult reading pace in characters per minute (~250 words per
  /// minute), used until enough active reading turns have been observed on
  /// this device (#4851).
  static const double defaultCharactersPerMinute = 1500;

  /// Pauses longer than this between page turns are treated as idle time and
  /// ignored by the reading pace estimator (#4851).
  static const Duration paceIdleCutoff = Duration(minutes: 3);

  /// Minimum active reading intervals before the reader's own pace replaces
  /// [defaultCharactersPerMinute] (#4851).
  static const int paceMinSamples = 3;

  /// Most recent active reading intervals kept in the rolling pace window
  /// (#4851).
  static const int paceWindowSamples = 20;

  /// Lower clamp for estimated reading pace in characters per minute so very
  /// slow skims do not yield implausible estimates (#4851).
  static const double minCharactersPerMinute = 200;

  /// Upper bound for a plausible active reading interval in characters per
  /// minute; faster advances (such as jumping via search or rapid flipping)
  /// are ignored rather than skewing the pace (#4851).
  static const double maxCharactersPerMinute = 6000;

  /// Average characters per word used to convert between characters per minute
  /// (from `ReadingPaceEstimator`) and words per minute (#4915). Matches
  /// [defaultCharactersPerMinute] (1500 cpm = 250 wpm).
  static const double charactersPerWord = 6.0;

  /// Default auto-advance reading speed in words per minute when the reader
  /// has not yet established a measured pace (#4915).
  static const int defaultAutoAdvanceWpm = 250;

  /// Slowest allowed auto-advance reading speed in words per minute (#4915).
  static const int minAutoAdvanceWpm = 50;

  /// Fastest allowed auto-advance reading speed in words per minute (#4915).
  static const int maxAutoAdvanceWpm = 800;

  /// Words-per-minute step applied by each slower or faster tap (#4915).
  static const int autoAdvanceWpmStep = 25;

  /// Fallback word count for a page when paginated metrics have not yet
  /// reported one (#4915).
  static const int defaultWordsPerPage = 250;

  /// Shortest time auto-advance stays on a single page (for example an
  /// illustration-only page) before turning (#4915).
  static const Duration minAutoAdvanceTurnDuration = Duration(seconds: 2);

  /// Tick interval driving the paged countdown line and smooth auto-scroll
  /// (#4915).
  static const Duration autoAdvanceTickInterval = Duration(milliseconds: 50);

  /// Approximate characters per line used to translate words per minute into
  /// vertical scroll speed in scrolling mode (#4915).
  static const double scrollCharactersPerLine = 60.0;

  /// How long a reader can stay on one place without turning a page or
  /// scrolling before active reading time stops counting (#4918).
  static const Duration readingIdleCutoff = Duration(minutes: 2);

  /// How often accumulated active reading time is sent to the Quark in small
  /// batches while a book is open (#4918).
  static const Duration readingTimeBatchInterval = Duration(seconds: 30);

  /// Maximum seconds sent in one `POST /api/v0/reading/time` request, matching
  /// the Quark's per-call clamp (#4917, #4918).
  static const int readingTimeMaxBatchSeconds = 600;
}
