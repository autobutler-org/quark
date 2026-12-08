import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// The header over one `PhotoGridSection`, pinned to the top of the viewport
/// by its `PhotoGrid` while the section scrolls past.
///
/// Opaque, in the page's background color, so the photos sliding under it
/// never show through. Styled like the sidebar's "Albums" header: small,
/// semi-bold, muted.
///
/// Key prefix: `photo_grid_section_<id>`, set by the grid.
///
/// ```dart
/// PhotoGridSectionHeader(label: 'March 2025');
/// ```
class PhotoGridSectionHeader extends StatelessWidget {
  /// Creates a header reading [label].
  const PhotoGridSectionHeader({required this.label, super.key});

  /// The header text.
  final String label;

  static const TextStyle _style = TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.8,
  );

  /// How tall every header is in [context]: one line of its text at the
  /// reader's text size, and its padding. Every header is exactly this tall,
  /// so a grid can say where any photo is without building the sections
  /// before it.
  static double extentOf(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final painter = TextPainter(
      text: TextSpan(
        text: 'M',
        style: DefaultTextStyle.of(context).style.merge(_style),
      ),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final extent = painter.height + 2 * tokens.spacingSm;
    painter.dispose();
    return extent;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ColoredBox(
      color: tokens.background,
      child: SizedBox(
        height: extentOf(context),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingSm + tokens.spacingXs,
          ),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _style.copyWith(color: tokens.mutedForeground),
            ),
          ),
        ),
      ),
    );
  }
}
