/// Tuning for the editors whose preview the Quark draws: light and color
/// (#4204) and perspective and lens (#4206).
abstract final class PhotoEditConfig {
  /// How long the sliders rest before the editor asks the Quark for a new
  /// preview. Each preview decodes the whole photo on the Quark, so a drag
  /// asks for one when it pauses rather than at every step.
  static const Duration previewDebounce = Duration(milliseconds: 250);

  /// The long side, in pixels, of the preview the Quark draws: sharp on a
  /// phone or a laptop screen, and a JPEG of a few hundred kilobytes.
  static const int previewMaxSide = 1280;

  /// The longest preset name, in characters, the Quark keeps (#4205).
  static const int maxPresetNameLength = 64;
}
