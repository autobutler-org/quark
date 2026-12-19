import 'package:material_ui/material_ui.dart';

import '../models/grantable_app.dart';
import '../settings/settings_row.dart';
import '../theme/quark_tokens.dart';

/// The row that shows the Quark's default apps (#5132): the apps every
/// account that follows the default can open, and a tap to change them.
///
/// Which apps are the default is the caller's state, [apps] in; [onEdit] out
/// opens whatever the caller uses to change them. Null [onEdit] disables the
/// row.
///
/// Key prefixes: `default_apps_tile` on the row.
///
/// ```dart
/// DefaultAppsTile(
///   apps: controller.defaultApps,
///   onEdit: openDefaultAppsDialog,
/// );
/// ```
class DefaultAppsTile extends StatelessWidget {
  /// Creates the row showing [apps].
  const DefaultAppsTile({required this.apps, this.onEdit, super.key});

  /// The default apps.
  final Set<GrantableApp> apps;

  /// Called when the admin taps the row to change the default. Null disables
  /// the row.
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final summary = GrantableApp.isAll(apps)
        ? 'Every app'
        : apps.isEmpty
        ? 'No apps'
        : GrantableApp.orderedLabels(apps).join(', ');
    return SettingsRow(
      key: const ValueKey('default_apps_tile'),
      title: const Text('Default apps'),
      subtitle: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: summary,
              style: TextStyle(
                color: tokens.foreground,
                fontWeight: FontWeight.w600,
              ),
            ),
            const TextSpan(
              text:
                  ' · What every account opens unless you give it its own '
                  'apps.',
            ),
          ],
        ),
        style: TextStyle(color: tokens.mutedForeground),
      ),
      chevron: true,
      onTap: onEdit,
    );
  }
}
