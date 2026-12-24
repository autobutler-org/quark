import 'package:material_ui/material_ui.dart';

import 'book_hyphenation.dart';

/// How a book's body text is aligned when the book leaves it to the reader.
enum BookTextAlign {
  /// Ragged right edge, even word spacing.
  left,

  /// Both edges straight, spacing stretched to fit.
  justify,
}

/// How consecutive paragraphs are separated in a book: blank space between
/// them or an indented first line.
enum BookParagraphStyle {
  /// Blank space after each paragraph, with a flush-left first line.
  gap,

  /// No blank space between paragraphs, with each first line indented.
  indent,
}

/// Everything about how a book's page looks in `QuarkBookView`.
///
/// Sizes are logical pixels before the system text size applies, so a reader
/// who has set large text on their device gets it on top of [fontSize]. A
/// null color takes the matching theme token: [textColor] the foreground,
/// [pageColor] the background, [linkColor] the primary color.
///
/// ```dart
/// const style = BookReaderStyle(fontSize: 22, lineHeight: 1.7);
/// ```
@immutable
class BookReaderStyle {
  /// Creates a reader style; the defaults suit most readers.
  const BookReaderStyle({
    this.fontFamily,
    this.fontSize = 20,
    this.fontWeight = FontWeight.w400,
    this.lineHeight = 1.6,
    this.sideMargin = 24,
    this.paragraphSpacing = 14,
    this.paragraphIndent = 0,
    this.textAlign = BookTextAlign.left,
    this.hyphenator,
    this.letterSpacing = 0,
    this.wordSpacing = 0,
    this.textColor,
    this.pageColor,
    this.linkColor,
  }) : assert(fontSize > 0, 'fontSize must be positive'),
       assert(lineHeight > 0, 'lineHeight must be positive'),
       assert(sideMargin >= 0, 'sideMargin cannot be negative'),
       assert(paragraphSpacing >= 0, 'paragraphSpacing cannot be negative'),
       assert(paragraphIndent >= 0, 'paragraphIndent cannot be negative');

  /// The default style: large, well-spaced text in the theme's colors.
  static const BookReaderStyle standard = BookReaderStyle();

  /// The font family; null uses the theme's body font.
  final String? fontFamily;

  /// The body text size, before the system text size scales it.
  final double fontSize;

  /// The body text weight.
  final FontWeight fontWeight;

  /// The line height as a multiple of [fontSize].
  final double lineHeight;

  /// The space between the text and each side of the page.
  final double sideMargin;

  /// The space after each paragraph.
  final double paragraphSpacing;

  /// The first-line indent of each paragraph, as a multiple of [fontSize].
  final double paragraphIndent;

  /// The alignment of paragraphs the book does not align itself.
  final BookTextAlign textAlign;

  /// Optional layout-time hyphenator applied to justified body prose (#4858).
  /// Null leaves automatic hyphenation off.
  final BookHyphenator? hyphenator;

  /// Extra space between letters.
  final double letterSpacing;

  /// Extra space between words.
  final double wordSpacing;

  /// The body text color; null uses the theme's foreground.
  final Color? textColor;

  /// The page color; null uses the theme's background.
  final Color? pageColor;

  /// The color of links; null uses the theme's primary color.
  final Color? linkColor;

  /// A copy with the given fields replaced. [withThemeColors] clears the
  /// colors.
  BookReaderStyle copyWith({
    String? fontFamily,
    double? fontSize,
    FontWeight? fontWeight,
    double? lineHeight,
    double? sideMargin,
    double? paragraphSpacing,
    double? paragraphIndent,
    BookTextAlign? textAlign,
    ValueGetter<BookHyphenator?>? hyphenator,
    double? letterSpacing,
    double? wordSpacing,
    Color? textColor,
    Color? pageColor,
    Color? linkColor,
  }) => BookReaderStyle(
    fontFamily: fontFamily ?? this.fontFamily,
    fontSize: fontSize ?? this.fontSize,
    fontWeight: fontWeight ?? this.fontWeight,
    lineHeight: lineHeight ?? this.lineHeight,
    sideMargin: sideMargin ?? this.sideMargin,
    paragraphSpacing: paragraphSpacing ?? this.paragraphSpacing,
    paragraphIndent: paragraphIndent ?? this.paragraphIndent,
    textAlign: textAlign ?? this.textAlign,
    hyphenator: hyphenator == null ? this.hyphenator : hyphenator(),
    letterSpacing: letterSpacing ?? this.letterSpacing,
    wordSpacing: wordSpacing ?? this.wordSpacing,
    textColor: textColor ?? this.textColor,
    pageColor: pageColor ?? this.pageColor,
    linkColor: linkColor ?? this.linkColor,
  );

  /// A copy whose text, page, and link colors follow the theme again.
  BookReaderStyle withThemeColors() => BookReaderStyle(
    fontFamily: fontFamily,
    fontSize: fontSize,
    fontWeight: fontWeight,
    lineHeight: lineHeight,
    sideMargin: sideMargin,
    paragraphSpacing: paragraphSpacing,
    paragraphIndent: paragraphIndent,
    textAlign: textAlign,
    hyphenator: hyphenator,
    letterSpacing: letterSpacing,
    wordSpacing: wordSpacing,
  );

  @override
  bool operator ==(Object other) =>
      other is BookReaderStyle &&
      other.fontFamily == fontFamily &&
      other.fontSize == fontSize &&
      other.fontWeight == fontWeight &&
      other.lineHeight == lineHeight &&
      other.sideMargin == sideMargin &&
      other.paragraphSpacing == paragraphSpacing &&
      other.paragraphIndent == paragraphIndent &&
      other.textAlign == textAlign &&
      other.hyphenator == hyphenator &&
      other.letterSpacing == letterSpacing &&
      other.wordSpacing == wordSpacing &&
      other.textColor == textColor &&
      other.pageColor == pageColor &&
      other.linkColor == linkColor;

  @override
  int get hashCode => Object.hash(
    fontFamily,
    fontSize,
    fontWeight,
    lineHeight,
    sideMargin,
    paragraphSpacing,
    paragraphIndent,
    textAlign,
    hyphenator,
    letterSpacing,
    wordSpacing,
    textColor,
    pageColor,
    linkColor,
  );
}
