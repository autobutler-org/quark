import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/host_manager.dart';
import 'package:quark/widgets/layout/remote_access_pause_banner.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:tailnet_flutter/tailnet_flutter.dart';

/// The This device section of Settings (#5170, #5516), bucketed into
/// **Connection** (backend hosts and this device's remote access), **Photos on
/// this device** (phone photo backup, local photo cache, and kept albums),
/// **Files on this computer** or, on any other device, **Files on your
/// computers** (folder backup, #5574, in the Linux and Windows apps, and
/// how the account's other computers are doing, #5579), and
/// **App** (auto-refresh interval and demo mode).
///
/// In demo mode only **App** shows: the rest is about real Quarks and their
/// data (#5668).
///
/// Every "manage hosts" link in the app and the legacy `/settings/general`
/// redirect land here.
class SettingsDeviceTab extends StatelessWidget {
  /// Creates the This device section.
  const SettingsDeviceTab({
    required this.onHostsChanged,
    required this.refreshIntervalSeconds,
    required this.onRefreshIntervalChanged,
    required this.demoMode,
    required this.onDemoModeChanged,
    this.phoneBackup,
    this.photoCache,
    this.computerBackup,
    this.computerStatus,
    this.thisPhone,
    this.header,
    @visibleForTesting this.runsOnDeviceNode,
    super.key,
  });

  /// Called after a host is added, removed, or switched.
  final VoidCallback onHostsChanged;

  /// How often pages refresh themselves, in seconds; 0 is off.
  final int refreshIntervalSeconds;

  /// Called with the interval the user picked, in seconds.
  final ValueChanged<int> onRefreshIntervalChanged;

  /// Whether demo mode is on.
  final bool demoMode;

  /// Called when the user flips demo mode.
  final ValueChanged<bool> onDemoModeChanged;

  /// The Phone backup section (#4162); null on platforms without photo backup
  /// or while signed out.
  final Widget? phoneBackup;

  /// The section sizing and clearing photos kept on this device (#4221) and
  /// albums kept offline (#4222); null on the web.
  final Widget? photoCache;

  /// The Back up folders from this computer section (#5574); null outside the
  /// Linux and Windows apps or while signed out.
  final Widget? computerBackup;

  /// How the account's other computers are backing up (#5579); null when it
  /// has none or while signed out.
  final Widget? computerStatus;

  /// This device's own remote access switch and diagnostics (#4152). Null
  /// leaves the section out, as when no Quark is set. Where
  /// [EmbeddedTunnel.runsOnDeviceNode] is false (macOS, Windows, and web) the
  /// switch is left out: macOS and Windows say
  /// [desktopRemoteAccessUnavailable] once instead, and web says nothing
  /// (#3779, #4097). A Quark on the household's own network brings the switch
  /// back on macOS and Windows, which reach it without a node (#5660).
  final Widget? thisPhone;

  /// Shown above the section's content and scrolled with it, such as the
  /// page's disconnected banner; null shows nothing.
  final Widget? header;

  /// Overrides [EmbeddedTunnel.runsOnDeviceNode] in widget tests so tests can
  /// cover both an on-device node and a stubbed desktop host regardless of the
  /// host OS running the test suite.
  final bool? runsOnDeviceNode;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final onDevice =
        (runsOnDeviceNode ?? EmbeddedTunnel.runsOnDeviceNode) ||
        (AppSettings.instance.activeHostEntry?.ownTailnet ?? false);
    final thisPhone = onDevice
        ? this.thisPhone
        : this.thisPhone != null && !kIsWeb
        ? const Text(desktopRemoteAccessUnavailable)
        : null;
    final sectionGap = SizedBox(height: tokens.spacingMd);

    final groups =
        <({String key, String title, IconData icon, List<Widget> items})>[
          (
            key: 'connection',
            title: 'Connection',
            icon: QuarkIcons.lan_outlined,
            items: [
              if (!demoMode)
                QuarkSection(
                  title: 'Backend hosts',
                  child: HostManager(onChanged: onHostsChanged),
                ),
              if (thisPhone != null && !demoMode)
                QuarkSection(
                  key: const ValueKey('settings_this_device'),
                  title: 'Remote access',
                  child: thisPhone,
                ),
            ],
          ),
          (
            key: 'photos',
            title: 'Photos on this device',
            icon: QuarkIcons.photo_library,
            items: demoMode ? const [] : [?phoneBackup, ?photoCache],
          ),
          (
            key: 'files',
            title: computerBackup == null
                ? 'Files on your computers'
                : 'Files on this computer',
            icon: QuarkIcons.folder,
            items: demoMode ? const [] : [?computerBackup, ?computerStatus],
          ),
          (
            key: 'app',
            title: 'App',
            icon: QuarkIcons.tune,
            items: [
              QuarkSection(
                title: 'Auto-refresh interval',
                child: QuarkDropdownField<int>(
                  initialValue: refreshIntervalSeconds,
                  items: const [
                    DropdownMenuItem(value: 0, child: Text('Disabled')),
                    DropdownMenuItem(value: 10, child: Text('10 seconds')),
                    DropdownMenuItem(value: 15, child: Text('15 seconds')),
                    DropdownMenuItem(value: 30, child: Text('30 seconds')),
                    DropdownMenuItem(value: 60, child: Text('1 minute')),
                    DropdownMenuItem(value: 120, child: Text('2 minutes')),
                    DropdownMenuItem(value: 300, child: Text('5 minutes')),
                  ],
                  onChanged: (v) {
                    if (v != null) onRefreshIntervalChanged(v);
                  },
                ),
              ),
              SettingsRow.toggle(
                title: const Text('Demo mode'),
                subtitle: const Text(
                  'Look around with sample data. Your Quark is left alone.',
                ),
                value: demoMode,
                onChanged: onDemoModeChanged,
              ),
            ],
          ),
        ];

    final visibleGroups = [
      for (final group in groups)
        if (group.items.isNotEmpty) group,
    ];

    return ListView(
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        if (header != null) ...[header!, sectionGap],
        for (final (groupIndex, group) in visibleGroups.indexed) ...[
          if (groupIndex > 0) ...[
            SizedBox(height: tokens.spacingLg),
            Divider(height: 1, color: tokens.border),
            SizedBox(height: tokens.spacingMd),
          ],
          Row(
            key: ValueKey('settings_device_group_${group.key}'),
            children: [
              Icon(group.icon, size: 18, color: tokens.mutedForeground),
              SizedBox(width: tokens.spacingSm),
              Expanded(
                child: Text(
                  group.title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: tokens.spacingSm),
          for (final (index, item) in group.items.indexed) ...[
            if (index > 0) sectionGap,
            item,
          ],
        ],
      ],
    );
  }
}
