import 'package:material_ui/material_ui.dart';

/// Applies a multiplicative warm-light color-temperature filter around a book
/// reader subtree (#4861).
///
/// Unlike a translucent amber overlay (which turns dark and black themes into
/// glowing brown), a channel-gain `ColorFilter.matrix` keeps red untouched and
/// scales green and blue downward (`G' = G * (1 - 0.16 * w)`,
/// `B' = B * (1 - 0.48 * w)`). Pure black (`#000000`) stays completely off on
/// emissive displays, and every built-in reader palette keeps WCAG AAA body
/// text and WCAG AA link contrast even at full warmth (`1.0`).
///
/// When [warmth] is `0.0` (or below), [child] is returned directly without a
/// `ColorFiltered` save layer. Changes apply instantaneously in one frame with
/// no animation, honoring reduced motion automatically.
///
/// Key prefixes: `reader_warmth_filter` on the `ColorFiltered` node when
/// warmth is active.
///
/// ```dart
/// QuarkReaderWarmthFilter(
///   warmth: settings.warmth,
///   child: readerBody,
/// );
/// ```
class QuarkReaderWarmthFilter extends StatelessWidget {
  /// Creates a warmth filter around [child] at strength [warmth] in `[0, 1]`.
  const QuarkReaderWarmthFilter({
    required this.warmth,
    required this.child,
    super.key,
  });

  /// Maximum green-channel attenuation at full warmth (`warmth == 1.0`).
  static const double greenAttenuation = 0.16;

  /// Maximum blue-channel attenuation at full warmth (`warmth == 1.0`).
  static const double blueAttenuation = 0.48;

  /// Warmth strength from `0.0` (off, neutral) to `1.0` (warmest candlelight).
  /// Values outside `[0.0, 1.0]` are clamped.
  final double warmth;

  /// The reader subtree to warm.
  final Widget child;

  /// Builds the 4x5 multiplicative `ColorFilter.matrix` for [warmth], clamped
  /// to `[0.0, 1.0]`.
  static List<double> matrixFor(double warmth) {
    final w = warmth.clamp(0.0, 1.0).toDouble();
    return <double>[
      1.0,
      0,
      0,
      0,
      0,
      0,
      1.0 - greenAttenuation * w,
      0,
      0,
      0,
      0,
      0,
      1.0 - blueAttenuation * w,
      0,
      0,
      0,
      0,
      0,
      1.0,
      0,
    ];
  }

  /// Applies [matrixFor] at [warmth] to [color], matching GPU
  /// `ColorFilter.matrix` math with channel rounding and clamping to
  /// `[0, 255]`.
  static Color applyToColor(Color color, double warmth) {
    final w = warmth.clamp(0.0, 1.0).toDouble();
    if (w <= 0) return color;
    final matrix = matrixFor(w);
    final r = (color.r * 255.0).roundToDouble();
    final g = (color.g * 255.0).roundToDouble();
    final b = (color.b * 255.0).roundToDouble();
    final a = (color.a * 255.0).roundToDouble();
    int channel(int row) {
      final i = row * 5;
      final value =
          matrix[i] * r +
          matrix[i + 1] * g +
          matrix[i + 2] * b +
          matrix[i + 3] * a +
          matrix[i + 4];
      return value.round().clamp(0, 255);
    }

    return Color.fromARGB(channel(3), channel(0), channel(1), channel(2));
  }

  @override
  Widget build(BuildContext context) {
    final w = warmth.clamp(0.0, 1.0).toDouble();
    if (w <= 0) return child;
    return ColorFiltered(
      key: const ValueKey('reader_warmth_filter'),
      colorFilter: ColorFilter.matrix(matrixFor(w)),
      child: child,
    );
  }
}
