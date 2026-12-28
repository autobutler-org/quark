import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// The button `QuarkVoiceMessage` makes of its row while a range of voice
/// messages is picked (#5839): [child] in an outline, in the primary color
/// when [isPicked], with none of its own controls working.
///
/// The row around it says what it is to a screen reader.
///
/// A part of `QuarkVoiceMessage`, tested through it, which gives it the key
/// `voice_message_pick_<id>`.
///
/// ```dart
/// VoicePickButton(isPicked: true, onPick: pick, child: row)
/// ```
class VoicePickButton extends StatelessWidget {
  /// Creates the button over [child].
  const VoicePickButton({
    required this.isPicked,
    required this.onPick,
    required this.child,
    super.key,
  });

  /// Whether the voice message is in the range.
  final bool isPicked;

  /// Called when it is tapped.
  final VoidCallback onPick;

  /// The voice message's row.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        excludeFromSemantics: true,
        mouseCursor: WidgetStateMouseCursor.clickable,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        onTap: onPick,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: Border.all(
              color: isPicked ? tokens.primary : tokens.border,
              width: isPicked ? 2 : 1,
            ),
            borderRadius: BorderRadius.circular(tokens.radiusMd),
          ),
          child: ExcludeSemantics(
            child: ExcludeFocus(child: AbsorbPointer(child: child)),
          ),
        ),
      ),
    );
  }
}
