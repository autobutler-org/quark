/// Tuning for the light and color editor (#4204).
abstract final class PhotoAdjustConfig {
  /// How long the sliders rest before the editor asks the Quark for a new
  /// preview. Each preview decodes the whole photo on the Quark, so a drag
  /// asks for one when it pauses rather than at every step.
  static const Duration previewDebounce = Duration(milliseconds: 250);

  /// The long side, in pixels, of the preview the Quark draws: sharp on a
  /// phone or a laptop screen, and a JPEG of a few hundred kilobytes.
  static const int previewMaxSide = 1280;
}
