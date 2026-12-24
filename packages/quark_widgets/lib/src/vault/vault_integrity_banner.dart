import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/vault_integrity_banner_data.dart';
import '../theme/quark_tokens.dart';

/// Prominent plain-language banner shown above an unlocked vault when its
/// integrity check detects a rollback, replacement, mismatch, or unopenable
/// items (#3617, #3703).
///
/// Purely presentational (data in, callbacks out): all copy comes from the
/// caller's `Errors` helper, and all confirmation dialogs and keystore writes
/// live in the parent page/controller. Wraps cleanly at narrow and wide
/// viewports and large text scales.
///
/// Key prefixes: `<keyPrefix>` on the banner surface (default
/// `vault_integrity_banner`), `<keyPrefix>_headline` on the headline,
/// `<keyPrefix>_message` on the detail text, `<keyPrefix>_primary` on the
/// primary action button, and `<keyPrefix>_secondary` on the secondary action
/// button.
///
/// ```dart
/// VaultIntegrityBanner(
///   headline: 'Your vault looks older than it was',
///   message:
///       'Your vault looks older than it was. Only continue if you restored '
///       'it yourself.',
///   severity: VaultIntegrityBannerSeverity.warning,
///   primaryActionLabel: 'Keep this version',
///   onPrimaryAction: confirmKeepVersion,
///   secondaryActionLabel: 'Refresh',
///   onSecondaryAction: refreshVault,
/// );
/// ```
class VaultIntegrityBanner extends StatelessWidget {
  /// Creates an integrity warning or notice banner.
  const VaultIntegrityBanner({
    required this.headline,
    required this.message,
    this.severity = VaultIntegrityBannerSeverity.warning,
    this.primaryActionLabel,
    this.onPrimaryAction,
    this.secondaryActionLabel,
    this.onSecondaryAction,
    this.isBusy = false,
    this.keyPrefix = 'vault_integrity_banner',
    super.key,
  });

  /// Short plain-language headline describing what changed.
  final String headline;

  /// Supporting plain-language detail with no technical jargon.
  final String message;

  /// Visual tone: amber warning, destructive alert, or calm notice.
  final VaultIntegrityBannerSeverity severity;

  /// Label for the primary button (for example `Keep this version` or
  /// `Use this vault`). Null hides the button.
  final String? primaryActionLabel;

  /// Called when the user taps the primary action button.
  final VoidCallback? onPrimaryAction;

  /// Label for the secondary button (for example `Refresh`). Null hides it.
  final String? secondaryActionLabel;

  /// Called when the user taps the secondary action button.
  final VoidCallback? onSecondaryAction;

  /// Whether a confirmation action is currently in progress. Disables buttons
  /// and replaces the primary button label with a [QuarkLoader].
  final bool isBusy;

  /// Prefix for every deterministic [ValueKey] inside this banner.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final accent = switch (severity) {
      VaultIntegrityBannerSeverity.warning => tokens.warning,
      VaultIntegrityBannerSeverity.destructive => tokens.error,
      VaultIntegrityBannerSeverity.info => tokens.primary,
    };
    final icon = switch (severity) {
      VaultIntegrityBannerSeverity.warning => QuarkIcons.warning_amber,
      VaultIntegrityBannerSeverity.destructive => QuarkIcons.error_outline,
      VaultIntegrityBannerSeverity.info => QuarkIcons.info_outline,
    };
    final hasPrimary =
        primaryActionLabel != null && primaryActionLabel!.isNotEmpty;
    final hasSecondary =
        secondaryActionLabel != null && secondaryActionLabel!.isNotEmpty;

    return Material(
      key: ValueKey(keyPrefix),
      color: accent.withValues(alpha: 0.14),
      shape: Border(bottom: BorderSide(color: accent.withValues(alpha: 0.45))),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingSm,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(icon, size: 20, color: accent),
                ),
                SizedBox(width: tokens.spacingSm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        headline,
                        key: ValueKey('${keyPrefix}_headline'),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: tokens.foreground,
                        ),
                      ),
                      SizedBox(height: tokens.spacingXs),
                      Text(
                        message,
                        key: ValueKey('${keyPrefix}_message'),
                        style: TextStyle(
                          fontSize: 13,
                          color: tokens.foreground,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (hasPrimary || hasSecondary) ...[
              SizedBox(height: tokens.spacingSm),
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingXs,
                children: [
                  if (hasPrimary)
                    FilledButton(
                      key: ValueKey('${keyPrefix}_primary'),
                      onPressed: isBusy ? null : onPrimaryAction,
                      child: isBusy
                          ? const QuarkLoader(size: 20)
                          : Text(primaryActionLabel!),
                    ),
                  if (hasSecondary)
                    OutlinedButton(
                      key: ValueKey('${keyPrefix}_secondary'),
                      onPressed: isBusy ? null : onSecondaryAction,
                      child: Text(secondaryActionLabel!),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
