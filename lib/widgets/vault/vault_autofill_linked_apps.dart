import 'package:material_ui/material_ui.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Displays native Android apps linked to a vault login entry and offers a
/// plain-words **Unlink** action for each app (#3601).
///
/// Renders nothing when [apps] is empty so entries without Android app links
/// look unchanged. Never displays signing certificate digests to non-technical
/// users; shows each app's human-readable name (with its package name muted
/// underneath when both are present).
///
/// Keys: `vault_linked_apps_section` on the section container and
/// `vault_unlink_app_<packageName>` on each app's unlink button.
class VaultAutofillLinkedApps extends StatelessWidget {
  /// Creates the linked Android apps section for [apps].
  const VaultAutofillLinkedApps({
    required this.apps,
    required this.onUnlink,
    this.isUnlinking = false,
    super.key,
  });

  /// Linked Android apps stored on the vault entry.
  final List<VaultAndroidApp> apps;

  /// Called when the user taps **Unlink** on a linked app.
  final ValueChanged<VaultAndroidApp> onUnlink;

  /// Disables the unlink buttons while an unlink save is in flight.
  final bool isUnlinking;

  @override
  Widget build(BuildContext context) {
    if (apps.isEmpty) return const SizedBox.shrink();
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    return Padding(
      key: const ValueKey('vault_linked_apps_section'),
      padding: EdgeInsets.fromLTRB(
        tokens.spacingMd,
        0,
        tokens.spacingMd,
        tokens.spacingMd,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
            child: Divider(color: tokens.border, height: 1),
          ),
          Padding(
            padding: EdgeInsets.only(bottom: tokens.spacingXs),
            child: Row(
              children: [
                Icon(QuarkIcons.smartphone, size: 18, color: tokens.foreground),
                SizedBox(width: tokens.spacingXs),
                Flexible(
                  child: Text(
                    'Linked Android apps',
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: tokens.foreground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          for (final app in apps)
            Padding(
              padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          app.displayName,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: tokens.foreground,
                          ),
                        ),
                        if (app.label.trim().isNotEmpty &&
                            app.label.trim() != app.packageName)
                          Text(
                            app.packageName,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: tokens.mutedForeground,
                            ),
                          ),
                      ],
                    ),
                  ),
                  SizedBox(width: tokens.spacingSm),
                  TextButton(
                    key: ValueKey('vault_unlink_app_${app.packageName}'),
                    onPressed: isUnlinking ? null : () => onUnlink(app),
                    child: const Text('Unlink'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
