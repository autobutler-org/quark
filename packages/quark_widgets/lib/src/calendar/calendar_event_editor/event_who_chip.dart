import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One choice in `EventWhoPicker`: **Everyone** or a person, with an icon or
/// avatar beside the words, tinted with the accent when chosen.
///
/// Key prefixes: `event_who_<id>`, so `event_who_everyone` and
/// `event_who_<username>`.
class EventWhoChip extends StatelessWidget {
  /// Creates the chip for [id] labeled [label].
  const EventWhoChip({
    required this.id,
    required this.avatar,
    required this.label,
    required this.selected,
    required this.onPressed,
    super.key,
  });

  /// What the chip stands for, which names its key.
  final String id;

  /// The icon or avatar before the words.
  final Widget avatar;

  /// The chip's words.
  final String label;

  /// Whether this is chosen.
  final bool selected;

  /// Called when the chip is tapped. Null disables the chip.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return FilterChip(
      mouseCursor: WidgetStateMouseCursor.clickable,
      key: ValueKey('event_who_$id'),
      avatar: avatar,
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      onSelected: onPressed == null ? null : (_) => onPressed!(),
      labelStyle: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w500,
        color: selected ? tokens.primary : tokens.secondaryForeground,
      ),
      backgroundColor: tokens.input,
      selectedColor: tokens.primary.withValues(alpha: 0.12),
      side: BorderSide(
        color: selected ? tokens.primary.withValues(alpha: 0.4) : tokens.border,
      ),
      shape: const StadiumBorder(),
      // A padded target, so every chip answers taps across 48dp (#2605).
      materialTapTargetSize: MaterialTapTargetSize.padded,
    );
  }
}
