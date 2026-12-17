/// What the quiet footer at the bottom of a book page shows (#4851).
///
/// The reader can cycle through these by tapping the footer line or pick one
/// directly in the "Progress" section of the "Text and page" panel.
enum BookProgressDisplay {
  /// Page number in the book (e.g. "Page 87 of 412").
  page('Page in book'),

  /// Percent of the book read (e.g. "21%").
  percent('Percent'),

  /// Estimated reading time remaining in the current chapter.
  chapterTimeLeft('Time left in chapter'),

  /// Estimated reading time remaining in the book.
  bookTimeLeft('Time left in book'),

  /// Current local time on this device.
  clock('Clock'),

  /// Blank footer with no progress text shown.
  none('Nothing');

  const BookProgressDisplay(this.label);

  /// The human-readable name shown in the "Progress" settings section.
  final String label;

  /// The next choice in cycle order when the reader taps the footer line.
  BookProgressDisplay get next => values[(index + 1) % values.length];

  /// Reads a stored choice name, or null when [name] is not a known choice.
  static BookProgressDisplay? parse(Object? name) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    return null;
  }
}
