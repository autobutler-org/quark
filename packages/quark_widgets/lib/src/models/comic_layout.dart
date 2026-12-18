/// How a comic viewer arranges its pages on screen (#4909).
enum ComicLayoutMode {
  /// One page fitted to the screen at a time.
  singlePage('Single page'),

  /// One page fitted to the viewport width with vertical scrolling, for tall
  /// pages on narrow screens.
  fitWidth('Fit width'),

  /// Two pages side by side on wide screens, with the cover (page 0) alone.
  /// Narrow viewports fall back to a single page at a time.
  twoPage('Two pages'),

  /// Continuous vertical scrolling from page to page, for strip comics.
  continuous('Continuous');

  const ComicLayoutMode(this.label);

  /// The human-readable label for menus and controls.
  final String label;
}
