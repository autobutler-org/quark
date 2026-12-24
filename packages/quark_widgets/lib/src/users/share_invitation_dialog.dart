import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_qr_code.dart';
import '../theme/quark_tokens.dart';

/// Shown to an admin right after creating a family-member invitation (#4450):
/// a QR code the person's phone can scan, plain instructions, and buttons to
/// copy the invitation link or code.
///
/// The code is shown only once because the Quark stores only its hash. If the
/// admin closes this dialog and needs to share again, they can cancel the
/// pending invitation in Settings > People and create a new one.
///
/// Key prefixes: `share_invitation_qr`, `share_invitation_copy_link`,
/// `share_invitation_copy_code`, and `share_invitation_done`.
///
/// ```dart
/// ShareInvitationDialog(
///   username: 'grandma',
///   qrLink: 'quark://app/invite?v=1&h=quark.local&c=abc123',
///   expiresLabel: 'Works once, for 7 days.',
///   onCopyLink: () => copy(shareLink),
///   onCopyCode: () => copy(code),
///   onDone: () => Navigator.of(context).pop(),
/// );
/// ```
class ShareInvitationDialog extends StatelessWidget {
  /// Creates the share-invitation dialog.
  const ShareInvitationDialog({
    required this.username,
    required this.qrLink,
    required this.expiresLabel,
    required this.onCopyLink,
    required this.onCopyCode,
    required this.onDone,
    super.key,
  });

  /// The invited person's username.
  final String username;

  /// The link encoded in the QR code (`quark://app/invite?...`).
  final String qrLink;

  /// Plain expiry note, such as "Works once, for 7 days.".
  final String expiresLabel;

  /// Copies the invitation link to the clipboard.
  final VoidCallback onCopyLink;

  /// Copies the invitation code to the clipboard.
  final VoidCallback onCopyCode;

  /// Closes the dialog.
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

    return AlertDialog(
      title: Text('Invite $username'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '1. Install the Quark app on $username\'s phone.\n'
                '2. Scan this code with their phone\'s camera, or send them '
                'the link below.\n'
                '3. They\'ll pick a password and can turn on photo backup '
                'with one tap.',
                style: theme.textTheme.bodyMedium,
              ),
              SizedBox(height: tokens.spacingMd),
              Center(
                child: QuarkQrCode(
                  key: const ValueKey('share_invitation_qr'),
                  data: qrLink,
                  semanticLabel: 'Invitation QR code for $username',
                ),
              ),
              SizedBox(height: tokens.spacingSm),
              Text(
                expiresLabel,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.mutedForeground,
                ),
              ),
              SizedBox(height: tokens.spacingMd),
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                alignment: WrapAlignment.center,
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('share_invitation_copy_link'),
                    onPressed: onCopyLink,
                    icon: const Icon(QuarkIcons.link, size: 18),
                    label: const Text('Copy link'),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('share_invitation_copy_code'),
                    onPressed: onCopyCode,
                    icon: const Icon(QuarkIcons.content_copy, size: 18),
                    label: const Text('Copy code'),
                  ),
                ],
              ),
              SizedBox(height: tokens.spacingMd),
              Text(
                'This code is shown only once. If it gets lost, cancel the '
                'pending invitation under People and send a new one.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.mutedForeground,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          key: const ValueKey('share_invitation_done'),
          onPressed: onDone,
          child: const Text('Done'),
        ),
      ],
    );
  }
}
