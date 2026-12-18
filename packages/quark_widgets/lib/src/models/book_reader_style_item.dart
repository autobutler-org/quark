import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

/// One reading style offered in `QuarkReaderStylesSection` (#4863): either a
/// built-in preset or one the reader saved to their account.
///
/// [previewFaces] holds one `(page, text)` pair for a fixed page color, or two
/// pairs (`(lightPage, lightText)` and `(darkPage, darkText)`) when the style
/// follows the app's light and dark theme.
///
/// ```dart
/// const item = BookReaderStyleItem(
///   id: 'night',
///   name: 'Night',
///   previewFaces: [(Color(0xFF000000), Color(0xFFC8A97E))],
///   isBuiltIn: true,
/// );
/// ```
@immutable
class BookReaderStyleItem {
  /// Creates a style item shown in the reader's Styles section.
  const BookReaderStyleItem({
    required this.id,
    required this.name,
    required this.previewFaces,
    this.fontFamily,
    this.fontWeight = FontWeight.w400,
    this.isBuiltIn = false,
  });

  /// Stable identifier for this style, used in keys and callbacks.
  final String id;

  /// Human-readable name shown on the style chip.
  final String name;

  /// The `(page, text)` color pairs drawn left to right in the preview badge.
  final List<(Color, Color)> previewFaces;

  /// The font family used to draw the preview "Aa", or null for the theme font.
  final String? fontFamily;

  /// The font weight used to draw the preview "Aa".
  final FontWeight fontWeight;

  /// Whether this is a shipped preset (which cannot be renamed or deleted).
  final bool isBuiltIn;

  @override
  bool operator ==(Object other) =>
      other is BookReaderStyleItem &&
      other.id == id &&
      other.name == name &&
      listEquals(other.previewFaces, previewFaces) &&
      other.fontFamily == fontFamily &&
      other.fontWeight == fontWeight &&
      other.isBuiltIn == isBuiltIn;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    Object.hashAll(previewFaces),
    fontFamily,
    fontWeight,
    isBuiltIn,
  );
}
