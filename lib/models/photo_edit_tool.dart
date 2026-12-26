/// One tool of the photo editor, each a tab of `PhotoEditPage` (#5492).
///
/// The viewer's Edit action opens the editor on the first tool that fits
/// the photo, and the tabs move between the rest, so the tools are one
/// place to go instead of a row each in a menu.
enum PhotoEditTool {
  /// Camera RAW development (#4208), offered only for a RAW photo.
  develop('Develop'),

  /// Light and color (#4204).
  adjust('Adjust'),

  /// Perspective and lens correction (#4206).
  straighten('Straighten'),

  /// Blur, pixelate, red-eye, clone and heal (#4207).
  retouch('Retouch'),

  /// Drawing, text and signatures (#4196).
  markup('Markup');

  const PhotoEditTool(this.label);

  /// The tab's text.
  final String label;

  /// The tools a photo gets, in tab order: every one for a RAW photo, and
  /// all but [develop] for any other.
  static List<PhotoEditTool> forPhoto({required bool isRaw}) => [
    for (final tool in values)
      if (isRaw || tool != develop) tool,
  ];
}
