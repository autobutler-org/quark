import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/settings/reset_quark_section.dart';
import 'package:quark/widgets/settings/offline_map_section.dart';
import 'package:quark/widgets/settings/rescan_music_section.dart';
import 'package:quark/widgets/settings/restart_quark_section.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Updates tab of Settings (#2350): the Quark's installed version, and,
/// for an admin, a **Maintenance** group: restarting Quark, scanning the music
/// library again (#3283) and, last in a danger-tinted box, resetting it (#4151).
/// OS and Quark updates are managed by NixOS rather than in-place self-update.
///
/// Called Updates rather than System, which names the Health, Storage and
/// Jobs page (#2351). The page owns the values; this tab renders them and
/// reports what the user picked.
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

  /// Shown above the tab's content and scrolled with it, such as the
  /// page's disconnected banner; null shows nothing.
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final error = Theme.of(context).colorScheme.error;
    final linkInset = QuarkTokens.of(context).spacingSm;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (header != null) ...[header!, const SizedBox(height: 24)],
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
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
                const SizedBox(height: 6),
                if (!hasHost)
                  const Text(
                    'Not connected — add your Quark address under Backend '
                    'hosts, on the General tab',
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
                      onPressed: () => onOpenReleaseNotes(installedReleaseUrl!),
                      icon: const Icon(QuarkIcons.open_in_new, size: 16),
                      label: const Text("What's in this release"),
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.symmetric(horizontal: linkInset),
                      ),
                    ),
                  ),
                if (hasHost) ...[
                  const SizedBox(height: 12),
                  Text(
                    'OS and Quark updates are managed by NixOS.',
                    key: const ValueKey('updates_managed_note'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
        ),
        if (hasHost && isAdmin) ...[
          const SizedBox(height: 24),
          QuarkSection(
            key: const ValueKey('settings_maintenance'),
            title: 'Maintenance',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: const [
                // Renders nothing unless something starts Quark again (#4019).
                RestartQuarkSection(),
                // Queues a scan of every drive's music (#3283).
                RescanMusicSection(),
                // Downloads the region's map the Locations view draws (#4278).
                OfflineMapSection(),
                // Wipes the household's whole device, so it lives here with
                // the device's upkeep, not under one account (#4151).
                ResetQuarkSection(),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
