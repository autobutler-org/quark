import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The "Two-factor authentication" section shown in Settings -> Account (#1341).
///
/// Displays whether TOTP two-factor authentication is Enabled or Off, with a
/// Set up action when off and a Disable action when enabled.
///
/// Keys: `settings_account_totp`, `settings_account_totp_status`,
/// `settings_account_totp_setup`, `settings_account_totp_disable`, and
/// `settings_account_totp_retry`.
class TotpSection extends StatelessWidget {
  /// Creates the two-factor authentication settings card.
  const TotpSection({
    required this.enabled,
    required this.isLoading,
    required this.onSetup,
    required this.onDisable,
    this.error,
    this.onRetry,
    super.key,
  });

  /// Whether TOTP two-factor authentication is currently enabled.
  final bool enabled;

  /// Whether the current status is loading.
  final bool isLoading;

  /// Error copy if loading status failed, or null.
  final String? error;

  /// Called when the user taps Set up.
  final VoidCallback onSetup;

  /// Called when the user taps Disable.
  final VoidCallback onDisable;

  /// Called when the user retries a failed status load.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final statusLabel = isLoading
        ? 'Checking…'
        : enabled
        ? 'Enabled'
        : 'Off';

    return Card(
      key: const ValueKey('settings_account_totp'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  QuarkIcons.verified_outlined,
                  color: enabled ? tokens.success : tokens.secondaryForeground,
                ),
                SizedBox(width: tokens.spacingSm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Two-factor authentication',
                        style: theme.textTheme.titleMedium,
                      ),
                      SizedBox(height: tokens.spacingXs),
                      Text(
                        statusLabel,
                        key: const ValueKey('settings_account_totp_status'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: enabled
                              ? tokens.success
                              : tokens.secondaryForeground,
                        ),
                      ),
                    ],
                  ),
                ),
                if (isLoading) const QuarkLoader(size: 20),
              ],
            ),
            SizedBox(height: tokens.spacingSm),
            Text(
              enabled
                  ? 'Sign-in requires a 6-digit code from your authenticator '
                        'app. Keep your recovery phrase safe in case you lose '
                        'access to your authenticator.'
                  : 'Require a 6-digit code from an authenticator app whenever '
                        'you sign in with your password.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: tokens.secondaryForeground,
              ),
            ),
            if (error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                error!,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: tokens.error,
                ),
              ),
            ],
            SizedBox(height: tokens.spacingMd),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: error != null && onRetry != null
                  ? OutlinedButton(
                      key: const ValueKey('settings_account_totp_retry'),
                      onPressed: isLoading ? null : onRetry,
                      child: const Text('Try again'),
                    )
                  : enabled
                  ? OutlinedButton(
                      key: const ValueKey('settings_account_totp_disable'),
                      onPressed: isLoading ? null : onDisable,
                      child: const Text('Disable'),
                    )
                  : FilledButton(
                      key: const ValueKey('settings_account_totp_setup'),
                      onPressed: isLoading ? null : onSetup,
                      child: const Text('Set up'),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
