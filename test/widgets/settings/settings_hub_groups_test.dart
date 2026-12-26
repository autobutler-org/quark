import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/settings_summary.dart';
import 'package:quark/widgets/settings/settings_hub_groups.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  SettingsHubItem findItem(List<SettingsHubGroup> groups, String id) =>
      groups.expand((g) => g.items).firstWhere((item) => item.id == id);

  test(
    'maps summary data into plain-language live status lines and badges',
    () {
      const summary = SettingsSummary(
        healthy: true,
        diskFreeBytes: 1200000000000,
        diskTotalBytes: 2000000000000,
        pendingRequests: 1,
        activeUsers: 4,
        protectionLevel: 'protected',
        updateState: 'up_to_date',
      );
      final groups = settingsHubGroups(
        showQuark: true,
        summary: summary,
        themeMode: ThemeMode.dark,
        themeColor: QuarkThemeColor.classic,
        highContrast: true,
        activeHostName: 'Home',
        username: 'ada',
        signedIn: true,
        totpEnabled: true,
        activeJobs: 2,
        connectionMode: ConnectionMode.local,
        appVersion: '0.72.0',
      );

      expect(
        findItem(groups, 'appearance').description,
        'Dark · Classic · High contrast',
      );
      expect(findItem(groups, 'device').description, 'Home');
      expect(
        findItem(groups, 'account').description,
        'Signed in as ada · Two-factor on',
      );

      final people = findItem(groups, 'people');
      expect(people.description, '1 request waiting');
      expect(people.badgeCount, 1);

      final storage = findItem(groups, 'storage');
      expect(storage.description, endsWith('free, protected'));

      final health = findItem(groups, 'health');
      expect(health.description, 'Working well');
      expect(health.badgeCount, 0);

      final jobs = findItem(groups, 'jobs');
      expect(jobs.description, '2 running');
      expect(jobs.badgeCount, 2);

      expect(
        findItem(groups, 'network').description,
        'Connected on your home network',
      );
      expect(findItem(groups, 'maintenance').description, 'Up to date');
      expect(findItem(groups, 'about').description, 'Version 0.72.0');
    },
  );

  test(
    'shows warning badges for health alerts, staged updates, and short recovery phrases',
    () {
      const summary = SettingsSummary(
        healthy: false,
        alerts: ['Disk is almost full', 'High CPU'],
        diskFreeBytes: 5000000000,
        diskTotalBytes: 100000000000,
        protectionLevel: 'unprotected',
        updateState: 'staged',
        stagedVersion: 'v0.73.0',
      );
      final groups = settingsHubGroups(
        showQuark: true,
        summary: summary,
        username: 'ada',
        signedIn: true,
        shortRecoveryPhrase: true,
      );

      final account = findItem(groups, 'account');
      expect(account.badgeCount, 1);
      expect(account.badgeTone, SettingsHubBadgeTone.warning);

      final health = findItem(groups, 'health');
      expect(health.description, '2 alerts');
      expect(health.badgeCount, 2);
      expect(health.badgeTone, SettingsHubBadgeTone.warning);

      final storage = findItem(groups, 'storage');
      expect(storage.description, endsWith('free, not backed up'));

      final maintenance = findItem(groups, 'maintenance');
      expect(maintenance.description, 'Update v0.73.0 ready');
      expect(maintenance.badgeCount, 1);
    },
  );

  test('finds folder backup only where the app offers it (#5574)', () {
    List<String> device({required bool supported, bool signedIn = true}) =>
        findItem(
          settingsHubGroups(
            showQuark: true,
            hasHost: true,
            signedIn: signedIn,
            supportsComputerBackup: supported,
          ),
          'device',
        ).settings;

    const entry = 'Back up folders from this computer';
    expect(device(supported: true), contains(entry));
    expect(device(supported: false), isNot(contains(entry)));
    expect(device(supported: true, signedIn: false), isNot(contains(entry)));
  });

  test('filters search entries by admin role, platform, and app grants', () {
    final adminGroups = settingsHubGroups(
      showQuark: true,
      hasHost: true,
      signedIn: true,
      supportsPhoneBackup: true,
      supportsPhoneAlerts: true,
      supportsAutofill: true,
      hasCalendar: true,
      hasChat: true,
      hasFiles: true,
      hasPhotos: true,
      hasMusic: true,
      hasBooks: true,
      hasVault: true,
      hasFeeds: true,
    );
    expect(adminGroups.first.items.map((item) => item.id).toList(), [
      'account',
      'appearance',
      'notifications',
      'apps',
      'device',
    ]);
    expect(
      findItem(adminGroups, 'notifications').settings,
      containsAll(['Notifications', 'Quiet hours', 'Backup alerts']),
    );
    expect(findItem(adminGroups, 'apps').settings, contains('Public holidays'));
    expect(
      findItem(adminGroups, 'account').settings,
      contains('Chat nickname'),
    );
    expect(
      findItem(adminGroups, 'apps').settings,
      isNot(contains('Chat nickname')),
    );
    expect(findItem(adminGroups, 'apps').settings, contains('Network drive'));
    expect(findItem(adminGroups, 'apps').settings, contains('Online lyrics'));
    expect(findItem(adminGroups, 'apps').settings, contains('Quark opens on'));
    expect(findItem(adminGroups, 'apps').settings, contains('Pinned apps'));
    expect(
      findItem(adminGroups, 'apps').settings,
      contains('Music player apps'),
    );
    expect(
      findItem(adminGroups, 'maintenance').settings,
      contains('Offline map'),
    );

    final memberWebGroups = settingsHubGroups(
      showQuark: false,
      hasHost: true,
      signedIn: true,
      supportsPhoneBackup: false,
      supportsPhotoCache: false,
      supportsPhoneAlerts: false,
      supportsAutofill: false,
      hasCalendar: false,
      hasChat: false,
      hasFiles: false,
      hasPhotos: false,
      hasMusic: false,
      hasBooks: false,
      hasVault: false,
      hasFeeds: false,
    );
    expect(
      findItem(memberWebGroups, 'device').settings,
      isNot(contains('Phone backup')),
    );
    expect(
      findItem(memberWebGroups, 'apps').settings,
      isNot(contains('Shared library')),
    );
    expect(
      findItem(memberWebGroups, 'apps').settings,
      isNot(contains('Network drive')),
    );
    expect(
      findItem(memberWebGroups, 'notifications').settings,
      isNot(contains('Chat alerts')),
    );
    expect(
      findItem(memberWebGroups, 'notifications').settings,
      isNot(contains('Quiet hours')),
    );
    expect(
      findItem(memberWebGroups, 'apps').settings,
      isNot(contains('Password autofill')),
    );
    expect(findItem(memberWebGroups, 'apps').settings, isNot(contains('OPDS')));

    final webWithChat = settingsHubGroups(
      showQuark: false,
      hasHost: true,
      signedIn: true,
      supportsPhoneAlerts: false,
      hasChat: true,
    );
    expect(
      findItem(webWithChat, 'notifications').settings,
      containsAll(['Chat alerts', 'Do Not Disturb']),
    );
  });

  test('settingsHealthSummary produces plain-language status and tone', () {
    expect(
      settingsHealthSummary(hasHost: false, disconnected: false, summary: null),
      (label: 'No Quark connected', tone: SettingsHealthTone.neutral),
    );
    expect(
      settingsHealthSummary(hasHost: true, disconnected: true, summary: null),
      (label: "Can't reach your Quark", tone: SettingsHealthTone.error),
    );
    expect(
      settingsHealthSummary(
        hasHost: true,
        disconnected: false,
        summary: const SettingsSummary(healthy: true),
      ),
      (label: 'Your Quark is working well', tone: SettingsHealthTone.good),
    );
    expect(
      settingsHealthSummary(
        hasHost: true,
        disconnected: false,
        summary: const SettingsSummary(healthy: false, alerts: ['Disk full']),
      ),
      (label: '1 health alert', tone: SettingsHealthTone.warning),
    );
  });
}
