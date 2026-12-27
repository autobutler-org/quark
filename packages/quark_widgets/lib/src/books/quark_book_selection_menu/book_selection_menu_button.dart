import 'package:material_ui/material_ui.dart';

import '../../models/book_selection_action.dart';
import '../../theme/quark_tokens.dart';

/// One tappable action button inside a `QuarkBookSelectionMenu`.
///
/// Renders [action]'s icon and label at a comfortable 48dp minimum touch target
/// using [tokens] so the menu matches the active reader palette.
class BookSelectionMenuButton extends StatelessWidget {
  /// Creates a button for [action] styled with [tokens].
  const BookSelectionMenuButton({
    required this.action,
    required this.tokens,
    this.keyPrefix = 'book_selection_action_',
    super.key,
  });

  /// The action label, icon, id, and callback.
  final BookSelectionAction action;

  /// The resolved tokens (from the active theme or reader palette).
  final QuarkTokens tokens;

  /// Prefix placed before `action.id` on the button's `ValueKey`.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final radius = BorderRadius.circular(tokens.radiusSm);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        key: ValueKey('$keyPrefix${action.id}'),
        onTap: action.onPressed,
        borderRadius: radius,
        focusColor: tokens.focus.withValues(alpha: 0.16),
        splashColor: tokens.primary.withValues(alpha: 0.14),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacingSm + tokens.spacingXs,
              vertical: tokens.spacingSm,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(action.icon, size: 18, color: tokens.foreground),
                SizedBox(width: tokens.spacingXs),
                Flexible(
                  child: Text(
                    action.label,
                    style: textTheme.labelLarge?.copyWith(
                      color: tokens.foreground,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
