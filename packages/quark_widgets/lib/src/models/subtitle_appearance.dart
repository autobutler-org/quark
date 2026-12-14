import 'package:flutter/widgets.dart';

/// How big subtitle text is drawn, relative to the video's height.
enum SubtitleSize {
  /// A twentieth of the picture's height.
  small('Small', 0.05),

  /// A sixteenth of the picture's height.
  medium('Medium', 0.0625),

  /// A twelfth of the picture's height.
  large('Large', 0.083);

  const SubtitleSize(this.label, this.heightFraction);

  /// The name a settings panel shows.
  final String label;

  /// The text's font size as a fraction of the height the overlay is given.
  final double heightFraction;
}

/// The color subtitle text is drawn in.
enum SubtitleColor {
  /// White text.
  white('White', Color(0xFFFFFFFF)),

  /// Yellow text, easier to pick out over a bright picture.
  yellow('Yellow', Color(0xFFFFE34D));

  const SubtitleColor(this.label, this.color);

  /// The name a settings panel shows.
  final String label;

  /// The text's color. Subtitles are drawn over the video, not the app, so
  /// it is the viewer's choice rather than a theme token.
  final Color color;
}

/// How subtitle text stands off the picture behind it.
enum SubtitleEdge {
  /// A dark outline around each letter.
  outline('Outline'),

  /// A dark box behind the text.
  box('Box');

  const SubtitleEdge(this.label);

  /// The name a settings panel shows.
  final String label;

  /// The outline's and the box's color: dark against any picture, like the
  /// video surface behind it.
  static const shade = Color(0xFF000000);
}

/// The look of subtitle text: its size, color and edge.
@immutable
class SubtitleAppearance {
  /// Creates an appearance; the defaults are medium white outlined text.
  const SubtitleAppearance({
    this.size = SubtitleSize.medium,
    this.color = SubtitleColor.white,
    this.edge = SubtitleEdge.outline,
  });

  /// How big the text is.
  final SubtitleSize size;

  /// The text's color.
  final SubtitleColor color;

  /// How the text stands off the picture.
  final SubtitleEdge edge;

  /// This appearance with the given parts changed.
  SubtitleAppearance copyWith({
    SubtitleSize? size,
    SubtitleColor? color,
    SubtitleEdge? edge,
  }) => SubtitleAppearance(
    size: size ?? this.size,
    color: color ?? this.color,
    edge: edge ?? this.edge,
  );

  @override
  bool operator ==(Object other) =>
      other is SubtitleAppearance &&
      other.size == size &&
      other.color == color &&
      other.edge == edge;

  @override
  int get hashCode => Object.hash(size, color, edge);
}
