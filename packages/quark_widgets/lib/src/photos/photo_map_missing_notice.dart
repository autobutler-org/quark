import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// A plain-language notice shown above the Locations map when no offline map
/// pack is installed on the Quark (#5265).
///
/// The map's photo markers and summary footer stay visible underneath; this
/// line explains why the map background itself is blank. When [onOpenSettings]
/// is given (for an admin), it offers a button to open Settings › Maintenance
/// › Offline map. When [onOpenSettings] is null (for everyone else), it tells
/// the reader to ask the person who manages their Quark to download a map in
/// Settings.
///
/// Key prefixes: `photo_map_missing_notice` on the bar and
/// `photo_map_missing_settings` on the admin-only settings button.
///
/// ```dart
/// PhotoMapMissingNotice(
///   onOpenSettings: isAdmin
///       ? () => context.go(AppRoutes.settingsTab(SettingsTab.maintenance))
///       : null,
/// );
/// ```
class PhotoMapMissingNotice extends StatelessWidget {
  /// Creates the notice. Pass [onOpenSettings] for an admin, or leave it null
  /// for a household member.
  const PhotoMapMissingNotice({this.onOpenSettings, super.key});

  /// Opens Settings › Maintenance where an admin can download an offline map.
  /// Null hides the button and shows the non-admin message instead.
  final VoidCallback? onOpenSettings;

  /// The width, at regular text size, below which the settings button moves
  /// onto its own line so neither the message nor the button cramps on a
  /// narrow phone or at large text sizes.
  static const double oneLineWidth = 420;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onOpenSettings = this.onOpenSettings;
    final message = onOpenSettings != null
        ? 'No map is installed on your Quark yet.'
        : 'No map is installed on your Quark yet. Ask the person who manages '
              'your Quark to download one in Settings.';
    return Container(
      key: const ValueKey('photo_map_missing_notice'),
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingSm,
      ),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Semantics(
        liveRegion: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final messageRow = Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: tokens.spacingSm,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    QuarkIcons.map,
                    size: 18,
                    color: tokens.secondaryForeground,
                  ),
                ),
                Expanded(
                  child: Text(
                    message,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: tokens.foreground),
                  ),
                ),
              ],
            );
            final action = onOpenSettings == null
                ? null
                : OutlinedButton(
                    key: const ValueKey('photo_map_missing_settings'),
                    onPressed: onOpenSettings,
                    child: const Text('Offline map settings'),
                  );
            final stacked =
                action != null &&
                constraints.maxWidth <
                    MediaQuery.textScalerOf(context).scale(oneLineWidth);
            if (!stacked) {
              return Row(
                spacing: tokens.spacingSm,
                children: [
                  Expanded(child: messageRow),
                  ?action,
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: tokens.spacingXs,
              children: [messageRow, action],
            );
          },
        ),
      ),
    );
  }
}
