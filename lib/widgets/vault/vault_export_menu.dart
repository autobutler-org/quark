import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/vault_export.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The vault page's Export chip, which opens a menu of the formats an export
/// can be saved in. On a phone, where the bar holds two actions, it is the
/// More chip instead, with the same entries and an optional biometric unlock
/// toggle when supported (#4234, #3595).
///
/// Keys: `vault_export` on the chip, `vault_export_<format>` (`json`, `csv`)
/// on its export entries, and `vault_biometric_toggle` when biometric unlock
/// is available.
class VaultExportMenu extends StatelessWidget {
  /// Creates the menu.
  const VaultExportMenu({
    required this.onExport,
    this.asMore = false,
    this.biometricEnabled,
    this.onToggleBiometric,
    super.key,
  });

  /// Called with the format chosen.
  final ValueChanged<VaultExportFormat> onExport;

  /// Whether the chip reads "More", for a phone's bar.
  final bool asMore;

  /// Whether biometric unlock is currently turned on for this device. Only
  /// used when [onToggleBiometric] is non-null.
  final bool? biometricEnabled;

  /// Toggles biometric unlock for this device. Null hides the menu item.
  final VoidCallback? onToggleBiometric;

  @override
  Widget build(BuildContext context) {
    final enabled = biometricEnabled ?? false;
    return QuarkBarMenuButton(
      buttonKey: const ValueKey('vault_export'),
      icon: asMore
          ? QuarkIcons.more_horiz_rounded
          : QuarkIcons.download_outlined,
      label: asMore ? 'More' : 'Export',
      tooltip: asMore ? 'More' : 'Export',
      menuChildren: [
        if (onToggleBiometric case final onToggle?)
          MenuItemButton(
            key: const ValueKey('vault_biometric_toggle'),
            onPressed: onToggle,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.fingerprint),
              label: Text(
                enabled
                    ? 'Turn off face or fingerprint unlock'
                    : 'Turn on face or fingerprint unlock',
              ),
            ),
          ),
        for (final format in VaultExportFormat.values)
          MenuItemButton(
            key: ValueKey('vault_export_${format.name}'),
            onPressed: () => onExport(format),
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.download_outlined),
              label: Text('Export as ${format.name.toUpperCase()}'),
            ),
          ),
      ],
    );
  }
}
