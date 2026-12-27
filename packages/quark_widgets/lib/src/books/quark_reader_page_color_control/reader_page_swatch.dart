import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One choice in `QuarkReaderPageColorControl`: a small page, [faces] side
/// by side, each showing "Aa" in its text color on its page color, with
/// [label] under it. The chosen one has a heavy ring.
class ReaderPageSwatch extends StatelessWidget {
  /// Creates the swatch named [label].
  const ReaderPageSwatch({
    required this.label,
    required this.faces,
    required this.selected,
    required this.onTap,
    super.key,
  });

  /// The swatch's width, which fits four in the panel on a phone.
  static const double width = 72;

  /// The height of the small page.
  static const double faceHeight = 48;

  /// The name under the swatch.
  final String label;

  /// The (page, text) pairs drawn left to right: one for a palette, two for
  /// a choice that follows the app's light and dark themes.
  final List<(Color, Color)> faces;

  /// Whether this is the chosen one.
  final bool selected;

  /// Called when the swatch is tapped.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final radius = BorderRadius.circular(tokens.radiusMd);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        borderRadius: radius,
        onTap: onTap,
        child: SizedBox(
          width: width,
          child: Column(
            spacing: tokens.spacingXs,
            children: [
              Container(
                height: faceHeight,
                decoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    color: selected ? tokens.primary : tokens.outline,
                    width: selected ? 3 : 1,
                  ),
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
                                  fontSize: 18,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Text(
                label,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontWeight: selected ? FontWeight.w700 : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
