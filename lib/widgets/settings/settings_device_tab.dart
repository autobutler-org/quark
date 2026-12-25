import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/host_manager.dart';
import 'package:quark/widgets/layout/remote_access_pause_banner.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:tailnet_flutter/tailnet_flutter.dart';

/// The This device section of Settings (#5170): backend hosts, auto-refresh
/// interval, phone photo backup (#4162), local photo cache and kept albums
/// (#4221, #4222), demo mode (#1746), and this device's own remote access
/// switch and diagnostics (#4152).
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

  /// This device's own remote access switch and diagnostics (#4152). Null
  /// leaves the section out, as when no Quark is set. Where
  /// [EmbeddedTunnel.runsOnDeviceNode] is false (macOS, Windows, and web) the
  /// switch is left out: macOS and Windows say
  /// [desktopRemoteAccessUnavailable] once instead, and web says nothing
  /// (#3779, #4097).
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
    final onDevice = runsOnDeviceNode ?? EmbeddedTunnel.runsOnDeviceNode;
    final thisPhone = onDevice
        ? this.thisPhone
        : this.thisPhone != null && !kIsWeb
        ? const Text(desktopRemoteAccessUnavailable)
        : null;
    final sectionGap = SizedBox(height: tokens.spacingMd);

    return ListView(
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        if (header != null) ...[header!, sectionGap],
        QuarkSection(
          title: 'Backend hosts',
          child: HostManager(onChanged: onHostsChanged),
        ),
        if (phoneBackup != null) ...[sectionGap, phoneBackup!],
        if (photoCache != null) ...[sectionGap, photoCache!],
        sectionGap,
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
        sectionGap,
        SettingsRow.toggle(
          title: const Text('Demo mode'),
          subtitle: const Text(
            'Shows bundled sample photos and albums instead of your '
            'library. Your real files are not affected.',
          ),
          value: demoMode,
          onChanged: onDemoModeChanged,
        ),
        if (thisPhone != null) ...[
          sectionGap,
          QuarkSection(
            key: const ValueKey('settings_this_device'),
            title: 'Remote access',
            child: thisPhone,
          ),
        ],
      ],
    );
  }
}
