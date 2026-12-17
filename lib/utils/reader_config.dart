import 'package:flutter/painting.dart' show FontWeight;
import 'package:quark_widgets/quark_widgets.dart' show BookFont;

/// The book reader's "Text and page" choices (#4853, #4859): each setting's
/// steps and where it starts. `ReaderSettings` holds a reader's picks; this
/// class says what there is to pick from.
abstract final class ReaderConfig {
  /// The text sizes the A− and A+ buttons and the slider step through, in
  /// logical pixels, smallest first. The top steps are large print and
  /// beyond, for readers who need much more than a phone's largest text.
  static const List<double> textSizes = [
    14,
    16,
    18,
    20,
    22,
    24,
    27,
    30,
    34,
    38,
    43,
    48,
    54,
  ];

  /// The text size a book opens at when the device's own text size is the
  /// standard one. A larger device text size starts higher up [textSizes].
  static const double defaultTextSize = 20;

  /// The boldness steps, lightest first: the weights the bundled fonts ship.
  static const List<FontWeight> weights = [
    FontWeight.w400,
    FontWeight.w500,
    FontWeight.w600,
    FontWeight.w700,
  ];

  /// The weight a book opens at.
  static const FontWeight defaultWeight = FontWeight.w400;

  /// When "Dark at night" starts, in minutes after midnight: 9 PM.
  static const int defaultNightStart = 21 * 60;

  /// When "Dark at night" ends, in minutes after midnight: 7 AM.
  static const int defaultNightEnd = 7 * 60;

  /// The page color "Dark at night" uses until the reader picks Black.
  static const String defaultNightColor = 'dark';

  /// The page colors "Dark at night" can use: the last of these picked.
  static const List<String> nightColors = ['dark', 'black'];

  /// Whether pictures are dimmed on a dark page until the reader says not.
  static const bool defaultDimPictures = true;

  /// How opaque a dimmed picture is drawn over a dark page.
  static const double dimmedPictureOpacity = 0.8;

  /// The fonts the Font section offers, in the order shown (#4854). Adding
  /// one is its files and an entry in [BookFont].
  static const List<BookFont> fonts = BookFont.values;

  /// The font a book opens in.
  static const BookFont defaultFont = BookFont.newsreader;
}
