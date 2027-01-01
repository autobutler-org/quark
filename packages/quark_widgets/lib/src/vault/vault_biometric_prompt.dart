import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// The biometric unlock screen shown when a locked vault has a cached key
/// protected by biometrics on this device (#3595): an icon, a headline, a
/// short sentence in plain words, the primary unlock button, and a button to
/// switch to the Quark password prompt instead.
///
/// Domain state and platform checks stay in the caller: [isBusy] and [error]
/// come in, and button taps call back out through [onUnlock] and
/// [onUsePassword].
///
/// Key prefixes: `vault_biometric_prompt`, `vault_biometric_unlock`, and
/// `vault_biometric_use_password`.
///
/// ```dart
/// VaultBiometricPrompt(
///   isBusy: controller.isBusy,
///   error: unlockError,
///   onUnlock: controller.unlockWithBiometrics,
///   onUsePassword: () => setState(() => preferPassword = true),
/// );
/// ```
class VaultBiometricPrompt extends StatelessWidget {
  /// Creates the biometric unlock prompt.
  const VaultBiometricPrompt({
    required this.onUnlock,
    required this.onUsePassword,
    this.title = 'Your vault is locked',
    this.message =
        'Use your face or fingerprint to open your vault on this device.',
    this.unlockLabel = 'Unlock',
    this.usePasswordLabel = 'Use Quark password instead',
    this.isBusy = false,
    this.error,
    super.key,
  });

  /// The headline.
  final String title;

  /// Plain-language guidance under the headline.
  final String message;

  /// The primary button's label.
  final String unlockLabel;

  /// The fallback button's label.
  final String usePasswordLabel;

  /// Whether a biometric check is running. Disables both buttons meanwhile.
  final bool isBusy;

  /// Why the last biometric check failed, composed by the caller. Null shows
  /// nothing.
  final String? error;

  /// Called when the user taps the primary biometric unlock button.
  final VoidCallback onUnlock;

  /// Called when the user chooses to unlock with their password instead.
  final VoidCallback onUsePassword;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Center(
      key: const ValueKey('vault_biometric_prompt'),
      child: SingleChildScrollView(
        padding: EdgeInsets.all(tokens.spacingLg),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(QuarkIcons.fingerprint, size: 48, color: tokens.primary),
              SizedBox(height: tokens.spacingMd),
              Text(
                title,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              SizedBox(height: tokens.spacingSm),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(color: tokens.mutedForeground),
              ),
              if (error case final text?) ...[
                SizedBox(height: tokens.spacingMd),
                Text(
                  text,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: tokens.error),
                ),
              ],
              SizedBox(height: tokens.spacingLg),
              FilledButton(
                key: const ValueKey('vault_biometric_unlock'),
                onPressed: isBusy ? null : onUnlock,
                child: isBusy ? const QuarkLoader(size: 20) : Text(unlockLabel),
              ),
              SizedBox(height: tokens.spacingSm),
              TextButton(
                key: const ValueKey('vault_biometric_use_password'),
                onPressed: isBusy ? null : onUsePassword,
                child: Text(usePasswordLabel),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
