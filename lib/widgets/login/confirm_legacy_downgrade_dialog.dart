import 'package:material_ui/material_ui.dart';
import 'package:quark/services/auth_secret.dart';

/// Confirms with the user before sending a raw password or recovery phrase
/// to a Quark that previously used derived keys for [UnexpectedLegacyClaimException.username]
/// on this device (#2784).
///
/// Returns `true` only when the user explicitly confirms; returns `false` on
/// Cancel or outside dismissal.
Future<bool> confirmLegacyDowngradeDialog(
  BuildContext context,
  UnexpectedLegacyClaimException error,
) async {
  final isPassword = error.kind == LegacyClaimKind.password;
  final secretLabel = isPassword ? 'password' : 'recovery phrase';
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      key: const ValueKey('legacy_downgrade_dialog'),
      title: Text(
        isPassword
            ? 'This Quark is asking for your password'
            : 'This Quark is asking for your recovery phrase',
      ),
      content: Text(
        'This device previously authenticated ${error.username} on this Quark '
        'without sending your $secretLabel. Asking for it directly now means '
        'this Quark was restored from an older backup or may be compromised. '
        'Sending your $secretLabel could let a compromised Quark open your '
        'chat history and vault data.',
      ),
      actions: [
        TextButton(
          key: const ValueKey('legacy_downgrade_cancel'),
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: const ValueKey('legacy_downgrade_confirm'),
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(dialogContext).colorScheme.error,
          ),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(
            isPassword ? 'Send password anyway' : 'Send recovery phrase anyway',
          ),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}
