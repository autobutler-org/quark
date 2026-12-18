/// The four highlight colors a reader can mark a passage in (#4870).
///
/// The order matches `QuarkReaderPalette.highlights` and the Quark's stored
/// color names (`yellow`, `green`, `blue`, `pink`).
enum BookHighlightColor {
  /// Warm yellow highlight, the default when no color has been picked yet.
  yellow('Yellow'),

  /// Soft green highlight.
  green('Green'),

  /// Soft blue highlight.
  blue('Blue'),

  /// Soft pink highlight.
  pink('Pink');

  const BookHighlightColor(this.label);

  /// Human-readable color name for tooltips and screen readers.
  final String label;

  /// Parses a stored color name (`yellow`, `green`, `blue`, `pink`), falling
  /// back to [yellow] for null, empty, or unknown values.
  static BookHighlightColor parse(String? name) =>
      values.asNameMap()[name] ?? yellow;
}
