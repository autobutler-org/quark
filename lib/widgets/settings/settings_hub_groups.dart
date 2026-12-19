import 'package:material_ui/material_ui.dart';
import 'package:quark/router.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings page's sections as its list shows them (#5166): what is this
/// account's and this device's, what is the whole Quark's, and help. A
/// section's id is its [SettingsTab.slug].
///
/// [showQuark] is whether the account sees the sections that look after the
/// whole Quark. Without it, the group holds Jobs alone, where every account
/// watches its own uploads.
List<SettingsHubGroup> settingsHubGroups({required bool showQuark}) => [
  SettingsHubGroup(
    title: 'For you',
    items: [
      _item(
        SettingsTab.general,
        QuarkIcons.tune,
        'General',
        'Theme, this device and how your apps behave',
      ),
      _item(
        SettingsTab.account,
        QuarkIcons.person_outline,
        'Account',
        'Password, recovery phrase and where you are signed in',
      ),
    ],
  ),
  SettingsHubGroup(
    title: 'This Quark',
    note: showQuark ? 'Changes here apply to the whole household.' : null,
    items: [
      if (showQuark) ...[
        _item(
          SettingsTab.people,
          QuarkIcons.group_outlined,
          'People',
          'Accounts, groups and requests to join',
        ),
        _item(
          SettingsTab.storage,
          QuarkIcons.storage,
          'Storage and backups',
          'Drives and how your files are protected',
        ),
        _item(
          SettingsTab.health,
          QuarkIcons.monitor_heart_outlined,
          'Health',
          'How the Quark is doing right now',
        ),
      ],
      _item(
        SettingsTab.jobs,
        QuarkIcons.pending_actions_outlined,
        'Jobs',
        'Uploads and other work in progress',
      ),
      if (showQuark) ...[
        _item(
          SettingsTab.network,
          QuarkIcons.lan_outlined,
          'Network and remote access',
          'Reaching the Quark away from home, and connected devices',
        ),
        _item(
          SettingsTab.maintenance,
          QuarkIcons.build_outlined,
          'Updates and maintenance',
          'Version, restart, repair and reset',
        ),
      ],
    ],
  ),
  SettingsHubGroup(
    title: 'Help',
    items: [
      _item(
        SettingsTab.about,
        QuarkIcons.info_outline,
        'About',
        'Version, help, terms and licenses',
      ),
    ],
  ),
];

SettingsHubItem _item(
  SettingsTab tab,
  IconData icon,
  String title,
  String description,
) => SettingsHubItem(
  id: tab.slug,
  icon: icon,
  title: title,
  description: description,
);
