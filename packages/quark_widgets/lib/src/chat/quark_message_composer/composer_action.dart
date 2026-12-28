import 'package:flutter/widgets.dart';

/// One thing `QuarkMessageComposer` offers beside its field, such as Attach or
/// Emoji: what `ComposerActionButton` draws as a button, or as a row of the
/// menu the actions share where the field would otherwise be squeezed (#5853).
@immutable
class ComposerAction {
  /// Creates an action that calls [onPressed], or that opens [choices].
  const ComposerAction({
    required this.id,
    required this.icon,
    required this.label,
    String? tooltip,
    this.onPressed,
    this.choices = const [],
  }) : tooltip = tooltip ?? label;

  /// The value of the `ValueKey` on the button or the row.
  final String id;

  /// The glyph, from `QuarkIcons`.
  final IconData icon;

  /// The words on a menu row.
  final String label;

  /// What the button says on hover and to a screen reader.
  final String tooltip;

  /// Called when the action is chosen. Null, with no [choices], disables it.
  final VoidCallback? onPressed;

  /// The rows of the menu the button opens. Empty calls [onPressed] instead.
  final List<ComposerAction> choices;
}
