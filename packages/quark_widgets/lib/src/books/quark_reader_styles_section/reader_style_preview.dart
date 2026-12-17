import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// Miniature "Aa" page swatch inside `ReaderStyleChip` showing a style's page
/// color, text color, font family and boldness.
class ReaderStylePreview extends StatelessWidget {
  /// Creates a preview swatch for [faces], drawn with [fontFamily] and
  /// [fontWeight].
  const ReaderStylePreview({
    required this.faces,
    this.fontFamily,
    this.fontWeight = FontWeight.w400,
    super.key,
  });

  /// Square side length of the miniature page swatch.
  static const double size = 30;

  /// The `(page, text)` pairs drawn side by side.
  final List<(Color, Color)> faces;

  /// The font family for the preview glyph, or null for the default.
  final String? fontFamily;

  /// The font weight for the preview glyph.
  final FontWeight fontWeight;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final radius = BorderRadius.circular(tokens.radiusSm);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(color: tokens.border),
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (page, text) in faces)
                Expanded(
                  child: ColoredBox(
                    color: page,
                    child: Center(
                      child: Text(
                        faces.length == 1 ? 'Aa' : 'A',
                        style: TextStyle(
                          color: text,
                          fontFamily: fontFamily,
                          fontWeight: fontWeight,
                          fontSize: 13,
                          height: 1,
                        ),
                        textScaler: TextScaler.noScaling,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
