import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../theme/quark_tokens.dart';

/// The top of a [ShareSheet] that offers to send a copy outside the Quark: a
/// heading, a line saying the copy is the recipient's to keep, and a button.
///
/// The button reports its own bounds in global coordinates through [onSend],
/// which an iPad needs to anchor the system share menu. While [isSending] it
/// shows progress and ignores taps.
///
/// A part of [ShareSheet], tested through it.
///
/// Keys: `share_send_copy` on the button and `share_send_copy_help` on the
/// line.
class SendCopySection extends StatelessWidget {
  /// Creates the section.
  const SendCopySection({
    required this.onSend,
    this.isSending = false,
    super.key,
  });

  /// Called with the button's global bounds when it is tapped.
  final ValueChanged<Rect> onSend;

  /// Whether a copy is on its way, which shows progress on the button.
  final bool isSending;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Outside this Quark',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        Text(
          'Send a copy with another app, like Messages or email. The copy is '
          "theirs to keep: changing access here won't take it back.",
          key: const ValueKey('share_send_copy_help'),
          style: TextStyle(color: tokens.mutedForeground),
        ),
        SizedBox(height: tokens.spacingSm),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Builder(
            builder: (buttonContext) => OutlinedButton.icon(
              key: const ValueKey('share_send_copy'),
              onPressed: isSending
                  ? null
                  : () {
                      final box = buttonContext.findRenderObject();
                      onSend(
                        box is RenderBox && box.hasSize
                            ? box.localToGlobal(Offset.zero) & box.size
                            : Rect.zero,
                      );
                    },
              icon: isSending
                  ? const QuarkLoader(size: 16)
                  : const Icon(QuarkIcons.share_outlined),
              label: const Text('Send a copy'),
            ),
          ),
        ),
      ],
    );
  }
}
