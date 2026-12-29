import 'package:material_ui/material_ui.dart';
import 'package:quark/models/settings_summary.dart';
import 'package:quark/router.dart';
import 'package:quark/services/storage_service.dart' show StorageDevice;
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Builds the one-line Quark health summary and tone for the top of Settings
/// (#5170).
({String label, SettingsHealthTone tone}) settingsHealthSummary({
  required bool hasHost,
  required bool disconnected,
  required SettingsSummary? summary,
}) {
  if (!hasHost) {
    return (label: 'No Quark connected', tone: SettingsHealthTone.neutral);
  }
  if (disconnected) {
    return (label: "Can't reach your Quark", tone: SettingsHealthTone.error);
  }
  if (summary == null) {
    return (label: 'Checking your Quark…', tone: SettingsHealthTone.neutral);
  }
  if (summary.healthy && summary.alerts.isEmpty) {
    return (label: 'Your Quark is working well', tone: SettingsHealthTone.good);
  }
  if (summary.alerts.isNotEmpty) {
    final count = summary.alerts.length;
    return (
      label: count == 1 ? '1 health alert' : '$count health alerts',
      tone: SettingsHealthTone.warning,
    );
  }
  return (
    label: 'Your Quark needs attention',
    tone: SettingsHealthTone.warning,
  );
}

/// The Settings page's sections as its list shows them (#5166, #5170): what is
/// this account's and this device's, what is the whole Quark's, and help. A
/// section's id is its [SettingsTab.slug].
///
/// [showQuark] is whether the account sees the sections that look after the
/// whole Quark. Without it, the group holds Jobs alone, where every account
/// watches its own uploads.
///
/// Live status lines and count badges are derived from data already in memory
/// plus the single lightweight [summary] response, falling back to plain static
/// descriptions when a value has not loaded.
List<SettingsHubGroup> settingsHubGroups({
  required bool showQuark,
  SettingsSummary? summary,
  ThemeMode themeMode = ThemeMode.system,
  QuarkThemeColor themeColor = QuarkThemeColor.classic,
  bool highContrast = false,
  String? activeHostName,
  bool? hasHost,
  bool demoMode = false,
  bool quietHoursEnabled = false,
  String? username,
  bool signedIn = false,
  bool shortRecoveryPhrase = false,
  bool? totpEnabled,
  int activeJobs = 0,
  ConnectionMode? connectionMode,
  String appVersion = '',
  bool supportsPhoneBackup = true,
  bool supportsComputerBackup = false,
  bool hasComputers = false,
  bool supportsPhotoCache = true,
  bool supportsPhoneAlerts = true,
  bool supportsAutofill = true,
  bool supportsConnectPhone = true,
  bool canConvertPhotoFormat = true,
  bool hasCalendar = true,
  bool hasChat = true,
  bool hasFiles = true,
  bool hasPhotos = true,
  bool hasMusic = true,
  bool hasBooks = true,
  bool hasVault = true,
  bool hasFeeds = true,
}) {
  final connectedHost = hasHost ?? (activeHostName ?? '').trim().isNotEmpty;
  final accountOnline = connectedHost && signedIn;
  return [
    SettingsHubGroup(
      title: 'For you',
      items: [
        _accountItem(
          signedIn: signedIn,
          hasHost: connectedHost,
          username: username,
          shortRecoveryPhrase: shortRecoveryPhrase,
          totpEnabled: totpEnabled,
          supportsConnectPhone: supportsConnectPhone,
          hasChat: hasChat,
        ),
        _item(
          SettingsTab.appearance,
          QuarkIcons.palette_outlined,
          'Appearance',
          _appearanceStatus(
            themeMode: themeMode,
            themeColor: themeColor,
            highContrast: highContrast,
          ),
          settings: [
            'Theme',
            'Light and dark mode',
            'High contrast',
            'Left-handed mode',
            if (accountOnline) 'Theme color',
            if (connectedHost && showQuark) "This Quark's default theme color",
          ],
        ),
        _item(
          SettingsTab.notifications,
          QuarkIcons.notifications_outlined,
          'Notifications',
          !accountOnline
              ? 'Sign in to manage alerts'
              : quietHoursEnabled
              ? 'Quiet hours on'
              : 'In-app, phone, and chat',
          settings: [
            if (accountOnline) ...[
              'Notifications',
              if (hasCalendar || hasFeeds || hasPhotos) 'In-app notifications',
              if (hasFeeds || hasPhotos) 'Quiet hours',
              if (showQuark) ...[
                'Admin alerts',
                'Backup alerts',
                'Camera card connected',
                'Only one admin',
              ],
              if (supportsPhoneAlerts && hasCalendar) ...[
                'Calendar alerts',
                'Morning summary',
              ],
              if (supportsPhoneBackup) 'Backup reminders',
              if (hasChat) ...['Chat alerts', 'Do Not Disturb', 'Hide names'],
            ],
          ],
        ),
        _item(
          SettingsTab.apps,
          QuarkIcons.apps,
          'Apps',
          'Calendar, photos, music, and books',
          settings: [
            if (accountOnline) ...['Quark opens on', 'Pinned apps'],
            if (hasCalendar) ...[
              'Calendar opens on',
              if (accountOnline) ...[
                'New event reminders',
                "Everyone's reminders",
                'Calendar color',
                'Public holidays',
              ],
            ],
            if (accountOnline && hasFiles) ...[
              'Network drive',
              'Device passwords',
            ],
            if (hasPhotos) ...[
              if (canConvertPhotoFormat) 'Photo downloads',
              'Photo details in downloads',
              if (accountOnline) ...[
                'Photo folders',
                'Looking back',
                if (showQuark) 'Shared library',
                'Photo map',
              ],
            ],
            if (hasMusic) ...[
              'Music volume leveling',
              if (accountOnline) ...[
                'Music equalizer',
                if (showQuark) 'Online lyrics',
                'Music player apps',
                'OpenSubsonic',
              ],
            ],
            if (accountOnline && hasBooks) ...[
              'Reading apps & e-readers',
              'OPDS',
            ],
            if (supportsAutofill && hasVault) 'Password autofill',
            if (accountOnline) ...[
              'Import from cloud provider',
              'Import from Google Drive',
            ],
          ],
        ),
        _item(
          SettingsTab.device,
          QuarkIcons.devices,
          'This device',
          _deviceStatus(activeHostName: activeHostName, demoMode: demoMode),
          settings: [
            'Backend hosts',
            'Manage hosts',
            if (supportsPhoneBackup && accountOnline) 'Phone backup',
            if (supportsComputerBackup && accountOnline)
              'Back up folders from this computer',
            if (hasComputers && accountOnline)
              supportsComputerBackup
                  ? ComputerBackupText.otherComputersTitle
                  : ComputerBackupText.computersTitle,
            if (supportsPhotoCache) ...['Photo cache', 'Kept albums'],
            'Auto-refresh interval',
            'Demo mode',
            if (connectedHost) ...[
              'Remote access on this device',
              'Details for support',
              if (signedIn) 'Connection speed',
            ],
          ],
        ),
      ],
    ),
    SettingsHubGroup(
      title: 'This Quark',
      note: showQuark ? 'Applies to the whole household.' : null,
      items: [
        if (showQuark) ...[
          _peopleItem(summary),
          _storageItem(summary),
          _healthItem(summary),
        ],
        _jobsItem(activeJobs),
        if (showQuark) ...[
          _item(
            SettingsTab.network,
            QuarkIcons.lan_outlined,
            'Network and remote access',
            _networkStatus(connectionMode),
            settings: const [
              'Connect a device',
              'Remote access',
              'Connected devices',
              'Device name',
              'Hostname',
              'SSH access',
              'Custom domain',
              'Details for support',
            ],
          ),
          _maintenanceItem(summary),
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
          appVersion.isNotEmpty
              ? 'Version $appVersion'
              : 'Version, help, terms and licenses',
          settings: const [
            'App version',
            'Help and support',
            'Terms of Service',
            'Privacy Policy',
            'API Explorer',
            'Data & Attributions',
            'Software Bill of Materials',
          ],
        ),
      ],
    ),
  ];
}

String _appearanceStatus({
  required ThemeMode themeMode,
  required QuarkThemeColor themeColor,
  required bool highContrast,
}) {
  final mode = switch (themeMode) {
    ThemeMode.system => 'System',
    ThemeMode.light => 'Light',
    ThemeMode.dark => 'Dark',
  };
  final color = themeColor.isCustom ? 'Custom color' : themeColor.label;
  return highContrast ? '$mode · $color · High contrast' : '$mode · $color';
}

String _deviceStatus({
  required String? activeHostName,
  required bool demoMode,
}) {
  final host = (activeHostName ?? '').trim();
  if (host.isEmpty) {
    return demoMode
        ? 'Demo mode · No Quark connected'
        : 'Hosts, backup, and cache';
  }
  return demoMode ? '$host · Demo mode' : host;
}

SettingsHubItem _accountItem({
  required bool signedIn,
  required bool hasHost,
  required String? username,
  required bool shortRecoveryPhrase,
  required bool? totpEnabled,
  required bool supportsConnectPhone,
  required bool hasChat,
}) {
  String description;
  if (!signedIn || username == null || username.isEmpty) {
    description = 'Profile, security, and sessions';
  } else if (shortRecoveryPhrase) {
    description = 'Make a new recovery phrase';
  } else if (totpEnabled == true) {
    description = 'Signed in as $username · Two-factor on';
  } else {
    description = 'Signed in as $username';
  }
  return _item(
    SettingsTab.account,
    QuarkIcons.person_outline,
    'Account',
    description,
    badgeCount: signedIn && shortRecoveryPhrase ? 1 : 0,
    badgeLabel: signedIn && shortRecoveryPhrase
        ? 'Short recovery phrase'
        : null,
    badgeTone: SettingsHubBadgeTone.warning,
    settings: [
      if (signedIn) ...[
        'Profile picture',
        if (hasHost && hasChat) 'Chat nickname',
        if (supportsConnectPhone) 'Connect a phone',
        if (hasHost) 'Two-factor authentication',
        'Change password',
        'Recovery phrase',
        'Sign out',
        'Sessions',
        if (hasHost) 'Share links',
        'Account and data',
        'Delete account',
      ],
    ],
  );
}

SettingsHubItem _peopleItem(SettingsSummary? summary) {
  final pending = summary?.pendingRequests ?? 0;
  final active = summary?.activeUsers ?? 0;
  final String description;
  if (pending > 0) {
    description = pending == 1
        ? '1 request waiting'
        : '$pending requests waiting';
  } else if (active > 0) {
    description = active == 1 ? '1 person' : '$active people';
  } else {
    description = 'Accounts, groups, and requests';
  }
  return _item(
    SettingsTab.people,
    QuarkIcons.group_outlined,
    'People',
    description,
    badgeCount: pending,
    badgeLabel: pending > 0 ? description : null,
    settings: const [
      'Requests to join',
      'Shared photo frames',
      'People',
      'Accounts',
      'Default apps',
      'Print household sheet',
      'Groups',
      'Recent decisions',
    ],
  );
}

SettingsHubItem _storageItem(SettingsSummary? summary) {
  String description = 'Drives and backups';
  if (summary != null && summary.diskTotalBytes > 0) {
    final free = '${StorageDevice.formatBytes(summary.diskFreeBytes)} free';
    description = switch (summary.protectionLevel) {
      'protected' => '$free, protected',
      'basic' => '$free, basic protection',
      'unprotected' => '$free, not backed up',
      _ => free,
    };
  }
  return _item(
    SettingsTab.storage,
    QuarkIcons.storage,
    'Storage and backups',
    description,
    settings: const [
      'Storage devices',
      'Drives',
      'Data protection',
      'Backups',
      'Backup schedule',
    ],
  );
}

SettingsHubItem _healthItem(SettingsSummary? summary) {
  var description = 'System status';
  var badgeCount = 0;
  if (summary != null) {
    if (summary.healthy && summary.alerts.isEmpty) {
      description = 'Working well';
    } else if (summary.alerts.isNotEmpty) {
      badgeCount = summary.alerts.length;
      description = badgeCount == 1 ? '1 alert' : '$badgeCount alerts';
    } else {
      description = 'Needs attention';
    }
  }
  return _item(
    SettingsTab.health,
    QuarkIcons.monitor_heart_outlined,
    'Health',
    description,
    badgeCount: badgeCount,
    badgeLabel: badgeCount > 0 ? '$description on Health' : null,
    badgeTone: SettingsHubBadgeTone.warning,
    settings: const ['CPU', 'Memory', 'Disk', 'Temperature', 'System check'],
  );
}

SettingsHubItem _jobsItem(int activeJobs) {
  final description = activeJobs > 0
      ? '$activeJobs running'
      : 'Background uploads and tasks';
  return _item(
    SettingsTab.jobs,
    QuarkIcons.pending_actions_outlined,
    'Jobs',
    description,
    badgeCount: activeJobs,
    badgeLabel: activeJobs > 0 ? '$activeJobs running' : null,
    settings: const ['Uploads', 'Conversions', 'Background jobs'],
  );
}

String _networkStatus(ConnectionMode? mode) => switch (mode) {
  ConnectionMode.local => 'Connected on your home network',
  ConnectionMode.remote => 'Connected through remote access',
  ConnectionMode.offline => 'Not reachable',
  null => 'Remote access and devices',
};

SettingsHubItem _maintenanceItem(SettingsSummary? summary) {
  var description = 'Version, restart, repair and reset';
  var badgeCount = 0;
  var badgeTone = SettingsHubBadgeTone.accent;
  String? badgeLabel;

  switch (summary?.updateState) {
    case 'up_to_date':
      description = 'Up to date';
    case 'staged':
      final version = summary?.stagedVersion ?? '';
      description = version.isNotEmpty
          ? 'Update $version ready'
          : 'Update ready';
      badgeCount = 1;
      badgeLabel = '1 update ready';
    case 'checking':
      description = 'Checking for updates';
    case 'disabled':
      description = 'Automatic updates off';
    case 'rolled_back':
      description = 'Last update rolled back';
      badgeCount = 1;
      badgeTone = SettingsHubBadgeTone.warning;
      badgeLabel = 'Last update rolled back';
    case 'failed':
      description = 'Last update could not install';
      badgeCount = 1;
      badgeTone = SettingsHubBadgeTone.warning;
      badgeLabel = 'Last update could not install';
    case 'deferred':
      description = 'Update waiting for quiet time';
  }

  return _item(
    SettingsTab.maintenance,
    QuarkIcons.build_outlined,
    'Updates and maintenance',
    description,
    badgeCount: badgeCount,
    badgeLabel: badgeLabel,
    badgeTone: badgeTone,
    settings: const [
      'Automatic updates',
      'Updates',
      'Version',
      'Keep it running',
      'Restart this Quark',
      'Rescan music',
      'Offline map',
      'Beta features',
      'Reset this Quark',
    ],
  );
}

SettingsHubItem _item(
  SettingsTab tab,
  IconData icon,
  String title,
  String description, {
  int badgeCount = 0,
  String? badgeLabel,
  SettingsHubBadgeTone badgeTone = SettingsHubBadgeTone.accent,
  List<String> settings = const [],
}) => SettingsHubItem(
  id: tab.slug,
  icon: icon,
  title: title,
  description: description,
  badgeCount: badgeCount,
  badgeLabel: badgeLabel,
  badgeTone: badgeTone,
  settings: settings,
);
