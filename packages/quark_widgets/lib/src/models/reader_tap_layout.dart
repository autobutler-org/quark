/// How tapping the left and right edges of a book page turns pages (#4864,
/// #4916).
enum ReaderTapLayout {
  /// Left third goes back, middle third opens the menu, and right third goes
  /// forward.
  standard,

  /// Mirrored for left-handed reading: left third goes forward, middle third
  /// opens the menu, and right third goes back.
  leftHanded,

  /// Both left and right thirds go forward; the middle third opens the menu.
  forwardAnywhere,
}
