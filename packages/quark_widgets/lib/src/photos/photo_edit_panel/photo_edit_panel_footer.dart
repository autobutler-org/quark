import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// The closing row of a photo editor's controls: one short line on how the
/// picked tool works on the left, and the history buttons on the right.
///
/// The buttons sit in the same corner whatever tool is picked, as Reset
/// does in the video editor's panels, so Undo never has to be looked for
/// after switching tools.
///
/// Key: [messageKey] on the line of text. Each of [actions] carries its own.
///
/// ```dart
/// PhotoEditPanelFooter(
///   message: 'Drag across what to outline.',
///   messageKey: const ValueKey('photo_markup_hint'),
///   actions: [
///     QuarkBarIconButton(
///       key: const ValueKey('photo_markup_undo'),
///       icon: QuarkIcons.undo,
///       tooltip: 'Undo',
///       onPressed: onUndo,
///     ),
///   ],
/// );
/// ```
class PhotoEditPanelFooter extends StatelessWidget {
  /// Creates the footer row.
  const PhotoEditPanelFooter({
    required this.message,
    required this.messageKey,
    required this.actions,
    super.key,
  });

  /// One short line on how to use the picked tool.
  final String message;

  /// Deterministic key on the line of text.
  final Key messageKey;

  /// The buttons at the end of the row, such as Undo and Redo.
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            message,
            key: messageKey,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground),
          ),
        ),
        SizedBox(width: tokens.spacingSm),
        ...actions,
      ],
    );
  }
}
