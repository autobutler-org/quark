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

  /// The most UTF-8 bytes of a device name sent to `PUT /api/v1/reading`,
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

  /// How many characters of the page a bookmark keeps as its excerpt, which
  /// is what finds its place again in a replaced edition of the book.
  static const int bookmarkExcerptCharacters = 200;

  /// The most jumps remembered for going back, so a long session of
  /// following links does not grow without bound.
  static const int keptJumps = 20;

  /// How long typing pauses before an in-book search request goes out (#4876).
  static const Duration searchDebounce = Duration(milliseconds: 300);

  /// Shortest query `GET /api/v1/books/search` accepts (in characters).
  static const int minSearchQuery = 2;

  /// Longest query `GET /api/v1/books/search` accepts (in characters).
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

  /// Maximum seconds sent in one `POST /api/v1/reading/time` request, matching
  /// the Quark's per-call clamp (#4917, #4918).
  static const int readingTimeMaxBatchSeconds = 600;

  /// How many pages of a PDF are sampled at low resolution to measure its
  /// text margins (#4904). For a shorter PDF every page is sampled; for a
  /// longer one, evenly spaced left/right page pairs across the interior.
  static const int pdfMarginSamplePages = 16;

  /// Longest side in pixels used when rendering a sample PDF page to find its
  /// ink bounds. Small enough to run quickly off the first frame on a phone,
  /// yet fine enough to locate margins to within ~1% of the page.
  static const int pdfMarginRenderMaxDimension = 180;

  /// Relative Rec. 709 luminance (`0.0` black to `1.0` white) below which an
  /// opaque rendered pixel counts as ink rather than white/off-white paper.
  static const double pdfMarginInkLuminanceThreshold = 0.92;

  /// Minimum alpha channel (`0..255`) for a rendered pixel to count as ink.
  static const int pdfMarginMinAlpha = 16;

  /// Minimum fraction of a page's pixels that must be ink for the page to
  /// count as non-blank. A blank page returns no ink bounds.
  static const double pdfMarginBlankInkFraction = 0.0005;

  /// Cumulative fraction of a page's total ink skipped from each edge when
  /// locating its ink box, so a tiny stray speck in a margin does not pull
  /// the bounds out toward the paper edge.
  static const double pdfMarginEdgeInkQuantile = 0.005;

  /// Lower/upper quantile across sampled pages of the same side (left-hand or
  /// right-hand) when computing the book's robust trim box, so one page with
  /// a stray mark or wide figure does not ruin the rest of the book.
  static const double pdfMarginSampleQuantile = 0.20;

  /// Small breathing room kept around the measured ink box on each side, as a
  /// fraction of the page's width or height, so letters do not touch the edge
  /// of the screen.
  static const double pdfMarginTrimPadding = 0.015;

  /// Minimum fraction of a page's width or height that must be trimmed away
  /// before trimming is applied; negligible borders are left untrimmed.
  static const double pdfMarginMinTrimFraction = 0.03;

  /// How far past the book's trim box (as a fraction of page width or height)
  /// a page's ink may reach before that page is treated as an outlier (a
  /// full-page figure or cover) and shown whole.
  static const double pdfMarginOutlierOverflow = 0.04;

  /// If both a page's ink width and ink height are smaller than this fraction
  /// of the book's trim box, the page is treated as a sparse outlier (such as
  /// a title page or half-title) and shown whole.
  static const double pdfMarginOutlierMinRatio = 0.45;

  /// The most PDFs whose measured margin trims are kept cached on this device.
  static const int maxCachedPdfMarginTrims = 200;
}
