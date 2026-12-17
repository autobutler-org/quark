/// A font a book can be read in (#4854). The files are bundled with this
/// package under the SIL Open Font License, each family's license beside
/// its files in `fonts/`, and every face that has an upright cut also has
/// its italic, so a book's italics are true italics and not slanted
/// upright letters.
///
/// A book font is not in the font manifest, so the app does not download it
/// at startup. `BookFonts.load` loads its faces the first time a book needs
/// them, under [fontFamily]; until then text in it falls back to another
/// font.
///
/// ```dart
/// await BookFonts.load(BookFont.literata);
/// Text('Chapter One', style: TextStyle(fontFamily: BookFont.literata.fontFamily));
/// ```
enum BookFont {
  /// The default book serif, also the app's wordmark.
  newsreader(
    label: 'Newsreader',
    description: 'Classic book type',
    files: [
      'Newsreader-Regular.ttf',
      'Newsreader-Medium.ttf',
      'Newsreader-SemiBold.ttf',
      'Newsreader-Bold.ttf',
      'Newsreader-Italic.ttf',
      'Newsreader-MediumItalic.ttf',
      'Newsreader-SemiBoldItalic.ttf',
      'Newsreader-BoldItalic.ttf',
    ],
  ),

  /// A serif designed for long reading on screens. Regular and bold only,
  /// to keep the app small.
  literata(
    label: 'Literata',
    description: 'Book type made for screens',
    files: [
      'Literata-Regular.ttf',
      'Literata-Bold.ttf',
      'Literata-Italic.ttf',
      'Literata-BoldItalic.ttf',
    ],
  ),

  /// Designed with the Braille Institute for readers with low vision; its
  /// letters are hard to confuse. Regular and bold only.
  atkinsonHyperlegible(
    label: 'Atkinson Hyperlegible',
    description: 'Letters that are hard to mix up',
    files: [
      'AtkinsonHyperlegible-Regular.ttf',
      'AtkinsonHyperlegible-Bold.ttf',
      'AtkinsonHyperlegible-Italic.ttf',
      'AtkinsonHyperlegible-BoldItalic.ttf',
    ],
  ),

  /// Weighted letter bottoms that help some readers with dyslexia. Regular
  /// and bold only, shipped unchanged as its license asks.
  openDyslexic(
    label: 'OpenDyslexic',
    description: 'Made for readers with dyslexia',
    files: [
      'OpenDyslexic-Regular.otf',
      'OpenDyslexic-Bold.otf',
      'OpenDyslexic-Italic.otf',
      'OpenDyslexic-Bold-Italic.otf',
    ],
  ),

  /// The app's own plain type, for readers who prefer letters without
  /// serifs.
  geist(
    label: 'Geist',
    description: 'Plain, like the rest of the app',
    files: [
      'Geist-Regular.ttf',
      'Geist-Medium.ttf',
      'Geist-SemiBold.ttf',
      'Geist-Bold.ttf',
      'Geist-Italic.ttf',
      'Geist-MediumItalic.ttf',
      'Geist-SemiBoldItalic.ttf',
      'Geist-BoldItalic.ttf',
    ],
  );

  const BookFont({
    required this.label,
    required this.description,
    required this.files,
  });

  /// The font's name, as the picker shows it.
  final String label;

  /// A few plain words on what the font is for.
  final String description;

  /// The font's files in this package's `fonts/` directory, the upright
  /// regular first.
  final List<String> files;

  /// The family name its faces are loaded under. It is not the manifest's
  /// `Newsreader` or `Geist`, which hold only upright cuts.
  String get fontFamily => 'QuarkBook${label.replaceAll(' ', '')}';
}
