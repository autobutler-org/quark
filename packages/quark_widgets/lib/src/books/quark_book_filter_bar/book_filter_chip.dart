import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One chip of `QuarkBookFilterBar`: a large, rounded choice tinted with the
/// primary color when [selected], with no check mark, so picking one does not
/// shift the chips beside it.
class BookFilterChip extends StatelessWidget {
  /// Creates the chip reading [label]; its key is the caller's.
  const BookFilterChip({
    required this.label,
    required this.selected,
    required this.onPressed,
    this.icon,
    super.key,
  });

  /// The chip's words.
  final String label;

  /// Whether the chip is the current choice, or, for **More filters**,
  /// whether any of its filters is on.
  final bool selected;

  /// Called when the chip is tapped.
  final VoidCallback onPressed;

  /// A glyph before [label], or null for none.
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final color = selected ? tokens.primary : tokens.secondaryForeground;
    return ChoiceChip(
      mouseCursor: WidgetStateMouseCursor.clickable,
      avatar: icon == null ? null : Icon(icon, size: 18, color: color),
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      onSelected: (_) => onPressed(),
      labelStyle: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: color,
      ),
      labelPadding: EdgeInsets.symmetric(horizontal: tokens.spacingSm),
      backgroundColor: tokens.input,
      selectedColor: tokens.primary.withValues(alpha: 0.12),
      side: BorderSide(
        color: selected ? tokens.primary.withValues(alpha: 0.4) : tokens.border,
      ),
      shape: const StadiumBorder(),
      // A padded target, so each chip answers taps across 48dp whatever the
      // platform (#2605).
      materialTapTargetSize: MaterialTapTargetSize.padded,
    );
  }
}
