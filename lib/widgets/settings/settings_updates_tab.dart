import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/settings/reset_quark_section.dart';
import 'package:quark/widgets/settings/offline_map_section.dart';
import 'package:quark/widgets/settings/rescan_music_section.dart';
import 'package:quark/widgets/settings/restart_quark_section.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The content of Settings' Maintenance section (#4152), which was Settings'
/// Updates tab (#2350): **Updates**, the Quark's installed version; then, for
/// an admin, **Keep it running**: restarting Quark, scanning the music library
/// again (#3283) and the offline map (#4278); the [betaFeatures] (#2542); and
/// last, in a danger-tinted box, resetting the Quark (#4151). OS and Quark
/// updates are managed by NixOS rather than in-place self-update.
///
/// The tab owns the values; this renders them and reports what the user
/// picked.
class SettingsUpdatesTab extends StatelessWidget {
  /// Creates the tab.
  const SettingsUpdatesTab({
    required this.hasHost,
    required this.isAdmin,
    required this.disconnected,
    required this.installedVersion,
    required this.installedReleaseUrl,
    required this.isLoadingVersion,
    required this.versionError,
    required this.onOpenReleaseNotes,
    this.onOpenUpdates,
    this.onOpenDisplaySpeaker,
    this.multiInstance = false,
    this.betaFeatures,
    this.header,
    super.key,
  });

  /// Whether a Quark address is set. Without one there is nothing to read.
  final bool hasHost;

  /// Whether the Quark says this user is an admin.
  final bool isAdmin;

  /// Whether the Quark is unreachable, which the page banner explains.
  final bool disconnected;

  /// How the Quark's version reads, or null before it is read.
  final String? installedVersion;

  /// Where the installed version's release notes live, or null.
  final String? installedReleaseUrl;

  /// Whether the version is being read.
  final bool isLoadingVersion;

  /// Why the version could not be read, or null.
  final String? versionError;

  /// Opens release notes at the given URL.
  final ValueChanged<String> onOpenReleaseNotes;

  /// Opens the Settings > Maintenance > Updates screen (#3113). Null hides the
  /// drill-down row.
  final VoidCallback? onOpenUpdates;

  /// Opens the Settings > Maintenance > Display speaker screen (#5466). Null
  /// hides the row, as on a Quark with no Bluetooth adapter.
  final VoidCallback? onOpenDisplaySpeaker;

  /// Whether the Quark is running in multi-instance mode, where updates are
  /// managed by deploying a newer container image (#2969).
  final bool multiInstance;

  /// The beta feature switches, under **Beta features** above the reset, for
  /// an admin. Null leaves the section out, as while the Quark has no betas.
  final Widget? betaFeatures;

  /// Shown above the tab's content and scrolled with it, such as the
  /// page's disconnected banner; null shows nothing.
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final error = Theme.of(context).colorScheme.error;
    final tokens = QuarkTokens.of(context);
    final linkInset = tokens.spacingSm;
    final sectionGap = SizedBox(height: tokens.spacingMd);
    return ListView(
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        if (header != null) ...[header!, sectionGap],
        QuarkSection(
          title: 'Updates',
          child: Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: EdgeInsets.all(tokens.spacingMd),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Names whose version this is. "Installed version" alone sat
                  // opposite the app's own line and left the reader to work out
                  // which was which (#2035).
                  const Text(
                    'Quark version (installed)',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  SizedBox(height: tokens.spacingXs),
                  if (!hasHost)
                    const Text(
                      'Not connected — add your Quark address under Backend '
                      'hosts, in Settings',
                    )
                  else if (isLoadingVersion)
                    const QuarkLoader(size: 20)
                  else if (versionError != null)
                    Text(
                      disconnected ? quarkDisconnectedShort : versionError!,
                      style: TextStyle(color: error),
                    )
                  else
                    Text(
                      installedVersion ?? 'Unknown',
                      style: const TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  if (installedReleaseUrl != null && !isLoadingVersion)
                    // Padded so the focus ring and the hover tint clear the
                    // icon and the label (#2954), then pulled back by that
                    // padding so the icon sits flush with the version above
                    // it. Still a 48dp target (#2605).
                    Transform.translate(
                      offset: Offset(
                        Directionality.of(context) == TextDirection.rtl
                            ? linkInset
                            : -linkInset,
                        0,
                      ),
                      child: TextButton.icon(
                        onPressed: () =>
                            onOpenReleaseNotes(installedReleaseUrl!),
                        icon: const Icon(QuarkIcons.open_in_new, size: 16),
                        label: const Text("What's in this release"),
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.symmetric(horizontal: linkInset),
                        ),
                      ),
                    ),
                  if (hasHost) ...[
                    SizedBox(height: tokens.spacingSm),
                    Text(
                      multiInstance
                          ? Errors.updatesManagedByImage
                          : 'OS and Quark updates are managed by NixOS.',
                      key: const ValueKey('updates_managed_note'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                  if (hasHost && isAdmin && onOpenUpdates != null) ...[
                    SizedBox(height: tokens.spacingSm),
                    Divider(height: 1, color: tokens.border),
                    SettingsRow(
                      key: const ValueKey('maintenance_open_updates'),
                      leading: const Icon(QuarkIcons.update),
                      title: const Text('Automatic updates'),
                      subtitle: const Text(
                        'Turn automatic updates on or off, pick a quiet time, '
                        'and check update status',
                      ),
                      chevron: true,
                      onTap: onOpenUpdates,
                    ),
                  ],
                  if (hasHost && isAdmin && onOpenDisplaySpeaker != null) ...[
                    SizedBox(height: tokens.spacingSm),
                    Divider(height: 1, color: tokens.border),
                    SettingsRow(
                      key: const ValueKey('maintenance_open_display_speaker'),
                      leading: const Icon(QuarkIcons.speaker),
                      title: const Text('Display speaker'),
                      subtitle: const Text(
                        'Pair the Bluetooth speaker your display plays '
                        'music through',
                      ),
                      chevron: true,
                      onTap: onOpenDisplaySpeaker,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (hasHost && isAdmin) ...[
          sectionGap,
          const QuarkSection(
            key: ValueKey('settings_maintenance'),
            title: 'Keep it running',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Renders nothing unless something starts Quark again (#4019).
                RestartQuarkSection(embedded: true),
                // Queues a scan of every drive's music (#3283).
                RescanMusicSection(embedded: true),
                // Downloads the region's map the Locations view draws (#4278).
                OfflineMapSection(embedded: true),
              ],
            ),
          ),
          if (betaFeatures != null) ...[
            sectionGap,
            QuarkSection(
              key: const ValueKey('settings_beta_features'),
              title: 'Beta features',
              child: betaFeatures!,
            ),
          ],
          // Wipes the household's whole device, so it lives here with the
          // device's upkeep, not under one account (#4151), and comes last.
          sectionGap,
          const ResetQuarkSection(),
        ],
      ],
    );
  }
}
