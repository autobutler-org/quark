/// How a PDF's pages are colored in a reader (#4904), as the Page color
/// section of the reader's panel offers it.
///
/// The PDF file itself is untouched: Sepia and Dark are drawn as color filters
/// over the rendered pages.
///
/// ```dart
/// QuarkReaderPdfPageColorControl(
///   selected: PdfPageColor.dark,
///   onChanged: controller.setPageColor,
/// );
/// ```
enum PdfPageColor {
  /// The PDF's own colors, untouched.
  original('Original'),

  /// A warm sepia tint over the page.
  sepia('Sepia'),

  /// Lightness inverted while hues stay intact, so text becomes light on dark
  /// without turning photographs into negatives.
  dark('Dark');

  const PdfPageColor(this.label);

  /// The choice's name as a reader sees it.
  final String label;
}
