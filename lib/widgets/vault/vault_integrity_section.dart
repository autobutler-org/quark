import 'package:material_ui/material_ui.dart';
import 'package:quark/services/vault_integrity.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Composes the vault integrity warning banner and/or calm unopenable-items
/// notice above the vault list from [VaultIntegrityAlert] and [Errors] copy
/// (#3617, #3703).
class VaultIntegritySection extends StatelessWidget {
  /// Creates the section. Renders empty when [alert] is null and
  /// [unopenableCount] is zero.
  const VaultIntegritySection({
    required this.alert,
    required this.unopenableCount,
    required this.isBusy,
    required this.onConfirmAlert,
    required this.onRefresh,
    super.key,
  });

  /// Active integrity alert, or null when the vault verified cleanly.
  final VaultIntegrityAlert? alert;

  /// Number of items that could not be decrypted or use a newer layout.
  final int unopenableCount;

  /// Whether accepting [alert] is currently running.
  final bool isBusy;

  /// Called when the user taps the banner's confirmation action (**Keep this
  /// version** or **Use this vault**).
  final VoidCallback onConfirmAlert;

  /// Called when the user taps **Refresh** on the banner.
  final VoidCallback onRefresh;

  static String? _formatDate(DateTime? timestamp) {
    if (timestamp == null) return null;
    final utc = timestamp.toUtc();
    final month = utc.month.toString().padLeft(2, '0');
    final day = utc.day.toString().padLeft(2, '0');
    return '${utc.year}-$month-$day';
  }

  @override
  Widget build(BuildContext context) {
    final currentAlert = alert;
    if (currentAlert == null && unopenableCount <= 0) {
      return const SizedBox.shrink();
    }

    final banner = currentAlert == null
        ? null
        : switch (currentAlert.kind) {
            VaultIntegrityProblemKind.rollback => VaultIntegrityBanner(
              headline: Errors.vaultIntegrityRollbackHeadline,
              message: Errors.vaultIntegrityRollbackDetail(
                formattedDate: _formatDate(currentAlert.servedWrittenAt),
                manifestStripped: currentAlert.manifestStripped,
              ),
              severity: VaultIntegrityBannerSeverity.warning,
              primaryActionLabel: Errors.vaultIntegrityKeepVersionAction,
              onPrimaryAction: onConfirmAlert,
              secondaryActionLabel: 'Refresh',
              onSecondaryAction: onRefresh,
              isBusy: isBusy,
            ),
            VaultIntegrityProblemKind.tampered => VaultIntegrityBanner(
              headline: Errors.vaultIntegrityTamperedHeadline,
              message: Errors.vaultIntegrityTamperedDetail(
                missingCount: currentAlert.missingCount,
                changedCount: currentAlert.changedCount,
                badManifest: currentAlert.badManifest,
              ),
              severity: VaultIntegrityBannerSeverity.destructive,
              primaryActionLabel: Errors.vaultIntegrityKeepVersionAction,
              onPrimaryAction: onConfirmAlert,
              secondaryActionLabel: 'Refresh',
              onSecondaryAction: onRefresh,
              isBusy: isBusy,
            ),
            VaultIntegrityProblemKind.fork => VaultIntegrityBanner(
              headline: Errors.vaultIntegrityForkHeadline,
              message: Errors.vaultIntegrityForkDetail,
              severity: VaultIntegrityBannerSeverity.warning,
              primaryActionLabel: Errors.vaultIntegrityKeepVersionAction,
              onPrimaryAction: onConfirmAlert,
              secondaryActionLabel: 'Refresh',
              onSecondaryAction: onRefresh,
              isBusy: isBusy,
            ),
            VaultIntegrityProblemKind.replaced => VaultIntegrityBanner(
              headline: Errors.vaultIntegrityReplacedHeadline,
              message: Errors.vaultIntegrityReplacedDetail,
              severity: VaultIntegrityBannerSeverity.warning,
              primaryActionLabel: Errors.vaultIntegrityUseVaultAction,
              onPrimaryAction: onConfirmAlert,
              secondaryActionLabel: 'Refresh',
              onSecondaryAction: onRefresh,
              isBusy: isBusy,
            ),
            VaultIntegrityProblemKind.pinCorrupt => VaultIntegrityBanner(
              headline: Errors.vaultIntegrityPinCorruptHeadline,
              message: Errors.vaultIntegrityPinCorruptDetail,
              severity: VaultIntegrityBannerSeverity.destructive,
              primaryActionLabel: Errors.vaultIntegrityKeepVersionAction,
              onPrimaryAction: onConfirmAlert,
              secondaryActionLabel: 'Refresh',
              onSecondaryAction: onRefresh,
              isBusy: isBusy,
            ),
            VaultIntegrityProblemKind.pinStorageError => VaultIntegrityBanner(
              headline: Errors.vaultIntegrityPinStorageHeadline,
              message: Errors.vaultIntegrityPinStorageDetail,
              severity: VaultIntegrityBannerSeverity.warning,
              secondaryActionLabel: 'Refresh',
              onSecondaryAction: onRefresh,
              isBusy: isBusy,
            ),
          };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ?banner,
        if (unopenableCount > 0)
          VaultIntegrityBanner(
            keyPrefix: 'vault_unopenable_notice',
            headline: Errors.vaultUnopenableItems(unopenableCount),
            message: Errors.vaultUnopenableItemsDetail,
            severity: VaultIntegrityBannerSeverity.info,
          ),
      ],
    );
  }
}
