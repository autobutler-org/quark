import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// A plain-language breadcrumb trail for classical music browsing, such as
/// `Composers > Ludwig van Beethoven > Symphony No. 5 in C minor, Op. 67`.
///
/// Ancestor segments are tappable buttons with 48 dp touch targets; the final
/// segment represents the current page.
///
/// Key prefixes: `classical_breadcrumb` on the container, and
/// `classical_breadcrumb_<index>` on each tappable ancestor segment.
///
/// ```dart
/// ClassicalBreadcrumb(
///   segments: const [
///     'Composers',
///     'Ludwig van Beethoven',
///     'Symphony No. 5 in C minor, Op. 67',
///   ],
///   onSelect: navigateToLevel,
/// );
/// ```
class ClassicalBreadcrumb extends StatelessWidget {
  /// Creates a breadcrumb trail over [segments].
  const ClassicalBreadcrumb({
    required this.segments,
    required this.onSelect,
    super.key,
  });

  /// Ordered plain-language labels from root to current page.
  final List<String> segments;

  /// Called with the index of a tapped ancestor segment (`0 .. segments.length - 2`).
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    if (segments.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    return Semantics(
      container: true,
      label: segments.join(' > '),
      child: Padding(
        key: const ValueKey('classical_breadcrumb'),
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingXs,
        ),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: tokens.spacingXs,
          runSpacing: tokens.spacingXs,
          children: [
            for (var i = 0; i < segments.length; i++) ...[
              if (i > 0)
                Icon(
                  QuarkIcons.chevron_right,
                  size: 16,
                  color: tokens.mutedForeground,
                ),
              if (i < segments.length - 1)
                TextButton(
                  key: ValueKey('classical_breadcrumb_$i'),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(
                      kMinInteractiveDimension,
                      kMinInteractiveDimension,
                    ),
                    padding: EdgeInsets.symmetric(horizontal: tokens.spacingSm),
                    foregroundColor: tokens.primary,
                    tapTargetSize: MaterialTapTargetSize.padded,
                  ),
                  onPressed: () => onSelect(i),
                  child: Text(
                    segments[i],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: kMinInteractiveDimension,
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    widthFactor: 1,
                    child: Text(
                      segments[i],
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.foreground,
                      ),
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
