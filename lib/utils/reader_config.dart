import 'package:flutter/painting.dart' show FontWeight;

/// The book reader's "Text and page" choices (#4853): each setting's steps
/// and where it starts. `ReaderSettings` holds a reader's picks; this class
/// says what there is to pick from.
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
}
