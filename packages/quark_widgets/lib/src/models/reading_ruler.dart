import 'package:flutter/foundation.dart';

/// How `QuarkReadingRuler` highlights the line or lines being read (#4913).
enum ReadingRulerStyle {
  /// A translucent colored band drawn over the active line(s).
  tinted('Tinted band'),

  /// Everything outside the active line(s) dimmed behind a soft veil.
  dimmed('Dim outside');

  const ReadingRulerStyle(this.label);

  /// The name shown in the Aa panel's Comfort section.
  final String label;
}

/// The color family of `QuarkReadingRuler`, resolved against the active
/// `QuarkReaderPalette` so every choice stays readable on every page color.
enum ReadingRulerColor {
  /// A neutral tint derived from the palette's page and text colors.
  neutral('Neutral'),

  /// Warm yellow from the palette's highlight set.
  yellow('Yellow'),

  /// Soft green from the palette's highlight set.
  green('Green'),

  /// Calm blue from the palette's highlight set.
  blue('Blue'),

  /// Soft pink from the palette's highlight set.
  pink('Pink');

  const ReadingRulerColor(this.label);

  /// The name shown to the reader and to screen readers.
  final String label;
}

/// How strongly `QuarkReadingRuler` tints the active band or dims the rest of
/// the page.
enum ReadingRulerStrength {
  /// A gentle tint or light dim.
  subtle('Light'),

  /// A balanced tint or medium dim.
  medium('Medium'),

  /// A fuller tint or deeper dim that still keeps text legible.
  strong('Strong');

  const ReadingRulerStrength(this.label);

  /// The name shown in the Aa panel's Comfort section.
  final String label;
}

/// A reader's reading ruler settings (#4913): whether it is on, whether it
/// tints the active lines or dims everything else, how many lines tall it is
/// (1, 2, or 3), its color choice, and its strength.
///
/// ```dart
/// const ruler = ReadingRulerSettings(
///   enabled: true,
///   style: ReadingRulerStyle.dimmed,
///   lines: 2,
/// );
/// ```
@immutable
class ReadingRulerSettings {
  /// Creates reading ruler settings.
  const ReadingRulerSettings({
    this.enabled = false,
    this.style = ReadingRulerStyle.tinted,
    this.lines = 1,
    this.color = ReadingRulerColor.yellow,
    this.strength = ReadingRulerStrength.medium,
  }) : assert(lines >= 1 && lines <= 3, 'lines must be 1, 2, or 3');

  /// The default state: turned off, ready with a medium one-line tinted band.
  static const ReadingRulerSettings off = ReadingRulerSettings();

  /// The line-count heights the Comfort section offers.
  static const List<int> lineChoices = [1, 2, 3];

  /// Whether the reading ruler is shown over the book view.
  final bool enabled;

  /// Whether the ruler draws a tinted band or dims everything outside it.
  final ReadingRulerStyle style;

  /// How many rendered lines tall the band is: 1, 2, or 3.
  final int lines;

  /// Which color from the active reader palette the ruler uses.
  final ReadingRulerColor color;

  /// How strong the band tint or outside dim veil is.
  final ReadingRulerStrength strength;

  /// A copy with the given fields replaced.
  ReadingRulerSettings copyWith({
    bool? enabled,
    ReadingRulerStyle? style,
    int? lines,
    ReadingRulerColor? color,
    ReadingRulerStrength? strength,
  }) => ReadingRulerSettings(
    enabled: enabled ?? this.enabled,
    style: style ?? this.style,
    lines: lines ?? this.lines,
    color: color ?? this.color,
    strength: strength ?? this.strength,
  );

  @override
  bool operator ==(Object other) =>
      other is ReadingRulerSettings &&
      other.enabled == enabled &&
      other.style == style &&
      other.lines == lines &&
      other.color == color &&
      other.strength == strength;

  @override
  int get hashCode => Object.hash(enabled, style, lines, color, strength);
}

/// The vertical bounds of one rendered line of text in a book view's
/// coordinate space, in logical pixels from the top of the viewport.
///
/// Optional [left] and [right] restrict the line to one column of a two-page
/// spread; when omitted, the band spans the full width of the view.
@immutable
class ReadingRulerLine {
  /// Creates a rendered line position from [top] to [bottom].
  const ReadingRulerLine({
    required this.top,
    required this.bottom,
    this.left,
    this.right,
  }) : assert(bottom >= top, 'bottom must not be above top');

  /// Distance from the top of the reading surface to the top of this line.
  final double top;

  /// Distance from the top of the reading surface to the bottom of this line.
  final double bottom;

  /// Optional left edge of the column this line belongs to.
  final double? left;

  /// Optional right edge of the column this line belongs to.
  final double? right;

  /// The rendered height of this line.
  double get height => bottom - top;

  /// The vertical midpoint of this line.
  double get center => (top + bottom) / 2;

  /// Whether this line belongs to the same horizontal column as [other].
  bool sameColumnAs(ReadingRulerLine other) =>
      left == other.left && right == other.right;

  /// A copy shifted vertically by [dy], optionally placed in [left]..[right].
  ReadingRulerLine shift(double dy, {double? left, double? right}) =>
      ReadingRulerLine(
        top: top + dy,
        bottom: bottom + dy,
        left: left ?? this.left,
        right: right ?? this.right,
      );

  @override
  bool operator ==(Object other) =>
      other is ReadingRulerLine &&
      other.top == top &&
      other.bottom == bottom &&
      other.left == left &&
      other.right == right;

  @override
  int get hashCode => Object.hash(top, bottom, left, right);

  @override
  String toString() =>
      'ReadingRulerLine(top: $top, bottom: $bottom, left: $left, right: $right)';
}
