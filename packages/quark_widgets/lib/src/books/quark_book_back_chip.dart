import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// The way back after a jump in a book: a raised pill reading [label], such
/// as "Back to Chapter 3", that calls [onBack] when tapped, with a close
/// button that calls [onDismiss].
///
/// The caller decides when it shows and where it goes back to. Both parts
/// are large targets. It appears without motion, so it needs nothing for
/// reduced motion.
///
/// Key prefixes: `book_back` on the pill and `book_back_dismiss` on its
/// close button.
///
/// ```dart
/// QuarkBookBackChip(
///   label: 'Back to Chapter 3',
///   onBack: controller.goBack,
///   onDismiss: controller.forgetJumps,
/// );
/// ```
class QuarkBookBackChip extends StatelessWidget {
  /// Creates the chip reading [label].
  const QuarkBookBackChip({
    required this.label,
    required this.onBack,
    required this.onDismiss,
    super.key,
  });

  /// The height of the pill: larger than the 48dp minimum, for readers who
  /// find small targets hard.
  static const double height = 56;

  /// What the pill says, such as "Back to Chapter 3".
  final String label;

  /// Called when the pill is tapped.
  final VoidCallback onBack;

  /// Called when the close button is tapped.
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final shape = StadiumBorder(side: BorderSide(color: tokens.border));
    return Material(
      color: tokens.card,
      elevation: 3,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: height),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Semantics(
                button: true,
                child: InkWell(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: const ValueKey('book_back'),
                  onTap: onBack,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: height),
                    child: Padding(
                      padding: EdgeInsetsDirectional.only(
                        start: tokens.spacingMd,
                        end: tokens.spacingSm,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: tokens.spacingSm,
                        children: [
                          Icon(QuarkIcons.undo, color: tokens.primary),
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: tokens.foreground,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('book_back_dismiss'),
              tooltip: 'Dismiss',
              icon: const Icon(QuarkIcons.close),
              color: tokens.secondaryForeground,
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(Size.square(height)),
              ),
              onPressed: onDismiss,
            ),
          ],
        ),
      ),
    );
  }
}
