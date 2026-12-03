import 'dart:ui';

/// Tuning values for the collage and animated GIF editors (#4190).
class MontageConfig {
  const MontageConfig._();

  /// The fewest photos either takes.
  static const int minPhotos = 2;

  /// The most photos a collage takes: its largest layout's tiles.
  static const int maxCollagePhotos = 9;

  /// The most photos an animated GIF plays.
  static const int maxAnimationPhotos = 30;

  /// The border a new collage starts with, as a fraction of its short side.
  static const double defaultBorder = .01;

  /// How long each photo of a new animation shows.
  static const Duration defaultFrameDelay = Duration(milliseconds: 500);

  /// How many previews an editor loads at once.
  static const int previewConcurrency = 4;

  /// The border colors a collage offers, the first being a new collage's.
  static const List<({Color color, String label})> borderColors = [
    (color: Color(0xFFFFFFFF), label: 'White'),
    (color: Color(0xFF000000), label: 'Black'),
    (color: Color(0xFFF5EBDD), label: 'Cream'),
    (color: Color(0xFF9E9E9E), label: 'Gray'),
    (color: Color(0xFF1E3A5F), label: 'Navy'),
  ];
}
