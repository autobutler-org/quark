/// How a PDF's pages are laid out in a reader (#4903), as the View section
/// of the reader's panel offers it.
///
/// ```dart
/// QuarkReaderPdfViewControl(mode: PdfViewMode.onePage, ...);
/// ```
enum PdfViewMode {
  /// One page at a time, turned like a book's.
  onePage('One page'),

  /// Two pages side by side on a wide screen; one page on a narrow one.
  twoPages('Two pages'),

  /// Every page in one long column.
  scrolling('Scrolling');

  const PdfViewMode(this.label);

  /// The mode's name as a reader sees it.
  final String label;
}

/// How a PDF's page is sized to the screen in a reader (#4903).
enum PdfPageFit {
  /// The whole page shows at once.
  wholePage('Whole page'),

  /// The page fills the screen's width, and may run past its bottom.
  pageWidth('Page width');

  const PdfPageFit(this.label);

  /// The fit's name as a reader sees it.
  final String label;
}

/// The page tint a PDF reader draws over its pages (#4904): [original]
/// leaves the PDF untouched, [sepia] adds a warm paper tint, and [dark]
/// inverts lightness while keeping hues so photographs do not turn into
/// negatives.
enum PdfPageColor {
  /// The PDF as printed, with no color filter.
  original('Original'),

  /// A warm sepia tint over the page.
  sepia('Sepia'),

  /// Light text on a dark page, with hues kept.
  dark('Dark');

  const PdfPageColor(this.label);

  /// The color's name as a reader sees it.
  final String label;
}
