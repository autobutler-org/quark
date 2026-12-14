import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/layout/admin_map_card.dart';
import 'package:quark/widgets/settings/hostname_section.dart';
import 'package:quark/widgets/settings/ssh_access_section.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The content of System's Network tab (#4152), which was Settings' Network
/// tab (#2350): the Quark's remote access, the connected devices, and, for
/// an admin, the [AdminMapCard] (#2484), the device name (#2344) and SSH
/// access. This device's own remote access moved to Settings › General.
///
/// The tab loads the data and builds [remoteAccess] and [connectedDevices];
/// this lays them out and says what is missing while no Quark is set.
class SettingsNetworkTab extends StatelessWidget {
  /// Creates the tab.
  const SettingsNetworkTab({
    required this.hasHost,
    required this.isAdmin,
    required this.remoteAccess,
    required this.connectedDevices,
    this.header,
    super.key,
  });

  /// Whether a Quark address is set. Without one there is nothing to read.
  final bool hasHost;

  /// Whether the Quark says this user is an admin; the device name (#2344)
  /// and SSH access (#2131) are theirs only.
  final bool isAdmin;

  /// The remote access card, shown while a Quark is set.
  final Widget remoteAccess;

  /// The connected devices card, shown while a Quark is set.
  final Widget connectedDevices;

  /// Shown above the tab's content and scrolled with it, such as the
  /// page's disconnected banner; null shows nothing.
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (header != null) ...[header!, const SizedBox(height: 24)],
        // Clients, people, disks and folder access each live on their own
        // page; this says which (#2484).
        if (isAdmin) ...[
          const AdminMapCard(here: AdminMapStop.clients),
          const SizedBox(height: 24),
        ],
        if (hasHost) ...[
          QuarkSection(title: 'Remote access', child: remoteAccess),
          const SizedBox(height: 24),
        ],
        QuarkSection(
          title: 'Connected devices',
          child: hasHost
              ? connectedDevices
              : const Text(
                  'Not connected — add your Quark address under Backend '
                  'hosts, in Settings',
                ),
        ),
        // Admin-only: what the device is called on the network (#2344), and
        // a shell login on it (#2131).
        if (hasHost && isAdmin) ...[
          const SizedBox(height: 24),
          // Brings its own heading and the gap under it, and takes no space
          // on a Quark that can't be renamed.
          const HostnameSection(),
          const QuarkSection(title: 'SSH access', child: SshAccessSection()),
        ],
      ],
    );
  }
}
