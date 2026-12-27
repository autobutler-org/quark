import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One entry of `QuarkBookContents`: its title, indented by how deeply it
/// is nested, a large target. The entry the reader is in is drawn bold in
/// the primary color with a bar at its start, and says so to a screen
/// reader. With no [onTap] it is a plain heading.
class BookContentsRow extends StatelessWidget {
  /// Creates the row for [title].
  const BookContentsRow({
    required this.tapKey,
    required this.title,
    required this.depth,
    required this.isCurrent,
    required this.onTap,
    super.key,
  });

  /// The smallest height of a row, above the 48dp minimum for readers who
  /// find small targets hard.
  static const double minHeight = 56;

  /// The deepest nesting that indents further, so a deep entry keeps room
  /// for its title on a phone.
  static const int maxIndent = 3;

  /// The key on the tappable part, for tests and `.probe` scripts.
  final Key tapKey;

  /// The entry's title.
  final String title;

  /// How deeply the entry is nested; 0 for a top-level entry.
  final int depth;

  /// Whether the reader is in this entry.
  final bool isCurrent;

  /// Called when the row is tapped; null for a heading.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final color = isCurrent
        ? tokens.primary
        : onTap == null
        ? tokens.secondaryForeground
        : tokens.foreground;
    final shown = title.trim().isEmpty ? 'Untitled' : title.trim();
    return Semantics(
      button: onTap != null,
      selected: isCurrent,
      label: isCurrent ? '$shown, where you are now' : shown,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        key: tapKey,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: minHeight),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: isCurrent ? tokens.primary.withValues(alpha: 0.12) : null,
              border: BorderDirectional(
                start: BorderSide(
                  color: isCurrent ? tokens.primary : Colors.transparent,
                  width: 4,
                ),
              ),
            ),
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                tokens.spacingMd +
                    math.min(depth, maxIndent) * tokens.spacingLg,
                tokens.spacingSm,
                tokens.spacingMd,
                tokens.spacingSm,
              ),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  shown,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: color,
                    fontWeight: isCurrent || depth == 0
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
