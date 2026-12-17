import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// The top-right callout inside `QuarkReaderTips` (#4916): an upward arrow
/// aligned toward the **Aa** button in the reader's app bar, with a plain-words
/// card explaining text size and page colors.
class ReaderTipsAppearanceCallout extends StatelessWidget {
  /// Creates the callout displaying [label].
  const ReaderTipsAppearanceCallout({required this.label, super.key});

  /// Plain-words explanation pointing at the **Aa** button.
  final String label;

  /// Horizontal inset from the trailing edge so the arrow lines up under the
  /// **Aa** button beside the reader's overflow menu button.
  static const double arrowTrailingInset = 56;

  /// Maximum width of the callout card so it stays compact on desktop while
  /// fitting comfortably inside a 360-wide phone viewport.
  static const double maxCardWidth = 260;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsetsDirectional.only(
        top: tokens.spacingSm,
        start: tokens.spacingMd,
        end: tokens.spacingMd,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        spacing: tokens.spacingXs,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: arrowTrailingInset),
            child: Icon(
              QuarkIcons.arrow_upward_rounded,
              size: 24,
              color: tokens.primary,
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: maxCardWidth),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.card,
                border: Border.all(color: tokens.outline),
                borderRadius: BorderRadius.circular(tokens.radiusMd),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.spacingMd,
                  vertical: tokens.spacingSm,
                ),
                child: Text(
                  label,
                  textAlign: TextAlign.end,
                  softWrap: true,
                  style: textTheme.bodySmall?.copyWith(
                    color: tokens.cardForeground,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
