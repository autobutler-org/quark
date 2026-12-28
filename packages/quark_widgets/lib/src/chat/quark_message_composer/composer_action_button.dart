import 'package:material_ui/material_ui.dart';

import '../../core/quark_menu_label.dart';
import '../../layout/quark_bar_icon_button.dart';
import '../../layout/quark_bar_menu_button.dart';
import 'composer_action.dart';

/// A [ComposerAction] as a button beside the field of a
/// `QuarkMessageComposer`: an icon button, or one that opens a menu when the
/// action has choices.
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

  @override
  Widget build(BuildContext context) => action.choices.isEmpty
      ? QuarkBarIconButton(
          key: ValueKey(action.id),
          icon: action.icon,
          tooltip: action.tooltip,
          onPressed: action.onPressed,
        )
      : QuarkBarMenuButton(
          buttonKey: ValueKey(action.id),
          icon: action.icon,
          tooltip: action.tooltip,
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
        );
}
