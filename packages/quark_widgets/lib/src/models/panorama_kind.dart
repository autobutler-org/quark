/// The two kinds of photo a viewer opens other than flat: a panorama, wider
/// than a screen, and a 360 photo, a whole sphere around the camera.
enum PanoramaKind {
  /// A wide photo opened at full height and panned sideways.
  panorama,

  /// An equirectangular 360 photo opened as a sphere to look around in.
  sphere,
}
