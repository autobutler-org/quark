import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// A calm banner shown on an unlocked vault offering to turn on face or
/// fingerprint unlock for this device (#3595).
///
/// Wraps gracefully at narrow widths and large text scales so the text and
/// buttons never overflow. All state and keystore work live in the caller.
///
/// Key prefixes: `vault_biometric_offer`, `vault_biometric_offer_enable`, and
/// `vault_biometric_offer_dismiss`.
///
/// ```dart
/// VaultBiometricOfferBanner(
///   isBusy: enabling,
///   onEnable: controller.enableBiometricUnlock,
///   onDismiss: controller.dismissBiometricOffer,
/// );
/// ```
class VaultBiometricOfferBanner extends StatelessWidget {
  /// Creates the offer banner.
  const VaultBiometricOfferBanner({
    required this.onEnable,
    required this.onDismiss,
    this.message =
        'Unlock your vault with your face or fingerprint on this device.',
    this.enableLabel = 'Turn on',
    this.dismissLabel = 'Not now',
    this.isBusy = false,
    super.key,
  });

  /// Plain-language prompt explaining the opt-in device unlock option.
  final String message;

  /// Label for the opt-in button.
  final String enableLabel;

  /// Label for the dismiss button.
  final String dismissLabel;

  /// Whether turning biometric unlock on is currently running.
  final bool isBusy;

  /// Called when the user opts in to biometric unlock.
  final VoidCallback onEnable;

  /// Called when the user dismisses the offer.
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Material(
      key: const ValueKey('vault_biometric_offer'),
      color: tokens.primary.withValues(alpha: 0.12),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingXs,
        ),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingXs,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(QuarkIcons.fingerprint, size: 18, color: tokens.primary),
                  SizedBox(width: tokens.spacingSm),
                  Flexible(
                    child: Text(
                      message,
                      style: TextStyle(fontSize: 13, color: tokens.foreground),
                    ),
                  ),
                ],
              ),
            ),
            Wrap(
              spacing: tokens.spacingXs,
              runSpacing: tokens.spacingXs,
              children: [
                TextButton(
                  key: const ValueKey('vault_biometric_offer_dismiss'),
                  onPressed: isBusy ? null : onDismiss,
                  child: Text(dismissLabel),
                ),
                FilledButton(
                  key: const ValueKey('vault_biometric_offer_enable'),
                  onPressed: isBusy ? null : onEnable,
                  child: isBusy
                      ? const QuarkLoader(size: 20)
                      : Text(enableLabel),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
