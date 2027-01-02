import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/vault_export.dart';
import 'package:quark/widgets/vault/vault_export_menu.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The unlocked vault's second bar row (#3589): "Passwords" on the left, and
/// New entry, New folder, Import and Export on the right.
///
/// Only a bar wider than a phone's shows it: on a phone the page puts the
/// first three behind a `+` button and Export in the bar's More menu, so the
/// search field is the first thing under the bar (#4234). Between that and
/// `QuarkAppBarBottom.collapseBreakpoint` the four give way to a menu labeled
/// "Manage", so the top bar keeps room for Lock.
///
/// Only the chips or the menu are ever on screen, so the menu's entries carry
/// the chips' keys: `vault_new_entry`, `vault_new_folder`, `vault_import`, and
/// `vault_export` with `vault_export_<format>` (`json`, `csv`) under it.
/// `app_bar_bottom_menu` is on the chip that opens the menu.
class VaultBarBottom extends StatelessWidget implements PreferredSizeWidget {
  /// Creates the row; each callback runs its action.
  const VaultBarBottom({
    required this.onNewEntry,
    required this.onNewFolder,
    required this.onImport,
    required this.onExport,
    this.biometricEnabled,
    this.onToggleBiometric,
    super.key,
  });

  /// Opens a blank entry. Null disables New entry while writes are paused.
  final VoidCallback? onNewEntry;

  /// Asks for a folder's name and makes it. Null disables New folder while
  /// writes are paused.
  final VoidCallback? onNewFolder;

  /// Picks a file to import. Null disables Import while one is running.
  final VoidCallback? onImport;

  /// Called with the export format chosen.
  final ValueChanged<VaultExportFormat> onExport;

  /// Whether biometric unlock is currently turned on for this device.
  final bool? biometricEnabled;

  /// Toggles biometric unlock for this device. Null hides the control.
  final VoidCallback? onToggleBiometric;

  @override
  Size get preferredSize => const Size.fromHeight(QuarkAppBarBottom.height);

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 2.5);
    final baseCollapse = onToggleBiometric == null
        ? QuarkAppBarBottom.collapseBreakpoint
        : 960.0;
    return QuarkAppBarBottom(
      collapseBelow: baseCollapse * textScale,
      lead: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          'Passwords',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(color: tokens.foreground),
        ),
      ),
      actions: [
        QuarkBarChip(
          key: const ValueKey('vault_new_entry'),
          icon: QuarkIcons.add,
          label: 'New entry',
          onPressed: onNewEntry,
        ),
        QuarkBarChip(
          key: const ValueKey('vault_new_folder'),
          icon: QuarkIcons.create_new_folder_outlined,
          label: 'New folder',
          tooltip: 'New folder',
          onPressed: onNewFolder,
        ),
        QuarkBarChip(
          key: const ValueKey('vault_import'),
          icon: QuarkIcons.upload_rounded,
          label: 'Import',
          onPressed: onImport,
        ),
        VaultExportMenu(onExport: onExport),
        if (onToggleBiometric case final onToggle?)
          QuarkBarChip(
            key: const ValueKey('vault_biometric_toggle'),
            icon: QuarkIcons.fingerprint,
            label: (biometricEnabled ?? false)
                ? 'Biometric unlock on'
                : 'Biometric unlock',
            tooltip: (biometricEnabled ?? false)
                ? 'Turn off face or fingerprint unlock'
                : 'Turn on face or fingerprint unlock',
            onPressed: onToggle,
          ),
      ],
      menuLabel: 'Manage',
      menuChildren: [
        MenuItemButton(
          key: const ValueKey('vault_new_entry'),
          onPressed: onNewEntry,
          child: quarkMenuLabel(
            leading: const Icon(QuarkIcons.add),
            label: const Text('New entry'),
          ),
        ),
        MenuItemButton(
          key: const ValueKey('vault_new_folder'),
          onPressed: onNewFolder,
          child: quarkMenuLabel(
            leading: const Icon(QuarkIcons.create_new_folder_outlined),
            label: const Text('New folder'),
          ),
        ),
        MenuItemButton(
          key: const ValueKey('vault_import'),
          onPressed: onImport,
          child: quarkMenuLabel(
            leading: const Icon(QuarkIcons.upload_rounded),
            label: const Text('Import'),
          ),
        ),
        QuarkSubmenuButton(
          key: const ValueKey('vault_export'),
          leadingIcon: const Icon(QuarkIcons.download_outlined),
          menuChildren: [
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
          child: const Text('Export'),
        ),
        if (onToggleBiometric case final onToggle?)
          MenuItemButton(
            key: const ValueKey('vault_biometric_toggle'),
            onPressed: onToggle,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.fingerprint),
              label: Text(
                (biometricEnabled ?? false)
                    ? 'Turn off face or fingerprint unlock'
                    : 'Turn on face or fingerprint unlock',
              ),
            ),
          ),
      ],
    );
  }
}
