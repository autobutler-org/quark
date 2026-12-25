import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// The closing row of every [VideoEditControls] panel: what the panel has
/// done so far on the left, and its Reset on the right (#4210).
///
/// Reset sits in the same corner in Rotate, Crop and Color, so it never has
/// to be looked for after switching tools.
///
/// Key: [resetKey] on the Reset button.
///
/// ```dart
/// VideoEditPanelFooter(
///   message: 'Turned 90° right',
///   resetKey: const ValueKey('video_edit_rotate_reset'),
///   onReset: onReset,
/// );
/// ```
class VideoEditPanelFooter extends StatelessWidget {
  /// Creates the footer row.
  const VideoEditPanelFooter({
    required this.message,
    required this.resetKey,
    required this.onReset,
    super.key,
  });

  /// One short line on the panel's state or how to use it.
  final String message;

  /// Deterministic key on the Reset button.
  final Key resetKey;

  /// Undoes this panel's edits. Null disables Reset.
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            message,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground),
          ),
        ),
        SizedBox(width: tokens.spacingSm),
        TextButton.icon(
          key: resetKey,
          onPressed: onReset,
          icon: const Icon(QuarkIcons.restart, size: 18),
          label: const Text('Reset'),
        ),
      ],
    );
  }
}
