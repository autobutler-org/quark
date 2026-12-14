/// What one row of a `TextDiffView` is.
enum TextDiffKind {
  /// A line both sides hold.
  unchanged,

  /// A line only the newer side holds.
  added,

  /// A line only the older side holds.
  removed,

  /// A run of unchanged lines left out; [TextDiffLine.skipped] counts them.
  skipped,
}

/// One row of a line diff, as a `TextDiffView` renders it.
///
/// The caller computes the diff; the package only draws it.
class TextDiffLine {
  /// A line of text: [kind] is unchanged, added or removed.
  const TextDiffLine({
    required this.kind,
    required this.text,
    this.oldNumber,
    this.newNumber,
  }) : skipped = 0;

  /// A gap of [skipped] unchanged lines that are not shown.
  const TextDiffLine.gap(this.skipped)
    : kind = TextDiffKind.skipped,
      text = '',
      oldNumber = null,
      newNumber = null;

  /// Which side or sides hold the line.
  final TextDiffKind kind;

  /// The line's text, without its line break. Empty for a gap.
  final String text;

  /// The line's 1-based number on the older side, null when it has none.
  final int? oldNumber;

  /// The line's 1-based number on the newer side, null when it has none.
  final int? newNumber;

  /// How many unchanged lines a gap stands for; 0 on any other row.
  final int skipped;
}
