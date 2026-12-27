import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// The **Automatic** choice that leads an `EventColorPicker` (#4838): a
/// rounded, outlined label in a 48dp target, ringed and checked like a
/// swatch while [selected], so the choice reads without its color. The label
/// wraps the row rather than clipping at a large text size.
class EventColorAutomaticChoice extends StatelessWidget {
  /// Creates the choice.
  const EventColorAutomaticChoice({
    required this.selected,
    required this.onTap,
    super.key,
  });

  /// Whether Automatic is the color chosen.
  final bool selected;

  /// Picks Automatic.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Semantics(
      label: 'Automatic',
      hint: 'The color of who it is for',
      selected: selected,
      inMutuallyExclusiveGroup: true,
      button: true,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        onTap: onTap,
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: kMinInteractiveDimension,
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.spacingXs),
            child: Center(
              widthFactor: 1,
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.spacingSm,
                  vertical: tokens.spacingXs,
                ),
                decoration: BoxDecoration(
                  color: tokens.input,
                  borderRadius: BorderRadius.circular(tokens.radiusLg),
                  border: Border.all(
                    color: selected ? tokens.foreground : tokens.border,
                    width: selected ? 2 : 1,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: tokens.spacingXs,
                  children: [
                    if (selected)
                      Icon(
                        QuarkIcons.check,
                        size: 16,
                        color: tokens.foreground,
                      ),
                    Flexible(
                      child: Text(
                        'Automatic',
                        style: TextStyle(color: tokens.foreground),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
