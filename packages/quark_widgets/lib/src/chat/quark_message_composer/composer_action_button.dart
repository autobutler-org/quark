import 'package:material_ui/material_ui.dart';

import '../../core/quark_menu_label.dart';
import '../../theme/quark_tokens.dart';
import 'composer_action.dart';

/// A [ComposerAction] as a button beside the field of a
/// `QuarkMessageComposer`: an icon button, or one that opens a menu when the
/// action has choices. It has no border or fill, so the field and Send stand
/// out beside it.
///
/// A part of `QuarkMessageComposer`, tested through it.
///
/// Keys: the action's id on the button, and each choice's id on its row.
///
/// ```dart
/// ComposerActionButton(
///   action: ComposerAction(
///     id: 'message_composer_emoji',
///     icon: QuarkIcons.add_reaction_outlined,
///     label: 'Emoji',
///     onPressed: openPicker,
///   ),
/// )
/// ```
class ComposerActionButton extends StatelessWidget {
  /// Creates the button for [action].
  const ComposerActionButton({required this.action, super.key});

  /// What the button does.
  final ComposerAction action;

  Widget _button(BuildContext context, VoidCallback? onPressed) {
    final tokens = QuarkTokens.of(context);
    return IconButton(
      key: ValueKey(action.id),
      icon: Icon(action.icon, size: 22),
      tooltip: action.tooltip,
      color: tokens.secondaryForeground,
      disabledColor: tokens.mutedForeground,
      constraints: const BoxConstraints.tightFor(
        width: kMinInteractiveDimension,
        height: kMinInteractiveDimension,
      ),
      onPressed: onPressed,
    );
  }

  @override
  Widget build(BuildContext context) => action.choices.isEmpty
      ? _button(context, action.onPressed)
      : MenuAnchor(
          menuChildren: [
            for (final choice in action.choices)
              MenuItemButton(
                key: ValueKey(choice.id),
                onPressed: choice.onPressed,
                child: quarkMenuLabel(
                  leading: Icon(choice.icon),
                  label: Text(choice.label),
                ),
              ),
          ],
          builder: (context, menu, _) =>
              _button(context, () => menu.isOpen ? menu.close() : menu.open()),
        );
}
