import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One choice chip in `RepeatPresetPicker` or `RepeatCustomPanel`: tinted with
/// the accent when chosen, wrapping cleanly when large text outgrows one line
/// (#4815).
///
/// Key prefixes: none of its own; the caller passes [chipKey].
class RepeatChoiceChip extends StatelessWidget {
  /// Creates a choice chip displaying [label].
  const RepeatChoiceChip({
    required this.label,
    required this.selected,
    required this.onSelected,
    this.chipKey,
    super.key,
  });

  /// The plain-English choice words.
  final String label;

  /// Whether this is the current choice.
  final bool selected;

  /// Called when the chip is tapped; null disables it.
  final VoidCallback? onSelected;

  /// Optional key attached to the underlying [ChoiceChip] for tests and Probe.
  final Key? chipKey;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ChoiceChip(
      mouseCursor: WidgetStateMouseCursor.clickable,
      key: chipKey,
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      onSelected: onSelected == null ? null : (_) => onSelected!(),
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
      // Standard density and a padded target, so the chip answers taps across
      // 48dp whatever the platform (#2605).
      materialTapTargetSize: MaterialTapTargetSize.padded,
    );
  }
}
