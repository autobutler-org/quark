/// The three panels of the photo geometry editor (#4206).
enum PhotoGeometryTool {
  /// Vertical and horizontal keystone sliders.
  perspective('Perspective'),

  /// Four corners dragged onto lines that should be straight.
  corners('Corners'),

  /// Lens distortion and vignetting.
  lens('Lens');

  const PhotoGeometryTool(this.label);

  /// The tool's name, as its tab reads.
  final String label;
}
