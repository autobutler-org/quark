import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/widgets/system/health_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;
import '../support/text_scale.dart';

/// Settings' sections for the whole Quark (#5166): Health, People, Storage,
/// Network, Maintenance and Jobs, each at its own URL. They were the tabs of
/// the Quark admin page (#2351, System until #4213). A member is shown only
/// Jobs.
void main() {
  final settings = AppSettings.instance;

  setUpAll(mockSecureStorage);

  /// The paths the page asked the Quark for, in order.
  final requests = <String>[];

  /// What the Quark answers, by path. Anything missing is a 404.
  final responses = <String, Object>{};

  Future<void> clearHosts() async {
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
  }

  setUp(() async {
    requests.clear();
    responses.clear();
    StorageService.invalidateDeviceCache();
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      requests.add(request.url.path);
      final body = responses[request.url.path];
      return body == null
          ? http.Response('', 404)
          : http.Response(jsonEncode(body), 200);
    });
    await clearHosts();
    await settings.addHost(
      HostEntry(name: 'Home', hostAddress: 'https://quark.local'),
    );
    settings.isAdmin.value = true;
  });

  tearDown(() async {
    EventsService.instance.stop();
    settings.isAdmin.value = false;
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    await clearHosts();
  });

  Future<GoRouter> pumpSettings(
    WidgetTester tester,
    String location,
    Size size,
  ) async {
    setViewport(tester, size);

    final r = GoRouter(initialLocation: location, routes: settingsRoutes);
    addTearDown(r.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        routerConfig: r,
      ),
    );
    await tester.pumpAndSettle();
    return r;
  }

  String at(GoRouter r) => r.routerDelegate.currentConfiguration.uri.toString();

  int healthCalls() => requests.where((p) => p == '$apiBasePath/health').length;

  const quarkTabs = [
    SettingsTab.people,
    SettingsTab.storage,
    SettingsTab.health,
    SettingsTab.jobs,
    SettingsTab.network,
    SettingsTab.maintenance,
  ];

  Finder row(SettingsTab tab) =>
      find.byKey(ValueKey('settings_hub_row_${tab.slug}'));

  testWidgets('a phone opens on the list, with every section for an admin '
      'under one line saying whose they are', (tester) async {
    final r = await pumpSettings(
      tester,
      AppRoutes.settings,
      const Size(360, 1800),
    );

    expect(at(r), '/settings');
    for (final tab in SettingsTab.values) {
      expect(row(tab), findsOneWidget, reason: tab.slug);
    }
    expect(find.text('Applies to the whole household.'), findsOneWidget);
    // The list asks the Quark for no section's data.
    expect(healthCalls(), 0);
    expect(requests, isNot(contains('$apiBasePath/jobs')));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a phone drills into a section and comes back to the list', (
    tester,
  ) async {
    final r = await pumpSettings(
      tester,
      AppRoutes.settings,
      const Size(360, 1800),
    );

    await tester.tap(row(SettingsTab.health));
    await tester.pumpAndSettle();
    expect(at(r), '/settings/health');
    expect(find.byType(HealthTab), findsOneWidget);
    expect(row(SettingsTab.health), findsNothing);

    await tester.tap(find.byKey(const ValueKey('settings_hub_back')));
    await tester.pumpAndSettle();
    expect(at(r), '/settings');
    expect(find.byType(HealthTab), findsNothing);
    expect(row(SettingsTab.health), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the system back button on a section returns to the list', (
    tester,
  ) async {
    final r = await pumpSettings(
      tester,
      AppRoutes.settingsTab(SettingsTab.jobs),
      const Size(360, 800),
    );

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(at(r), '/settings');
    expect(row(SettingsTab.jobs), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a wide window keeps the list beside the open section', (
    tester,
  ) async {
    await pumpSettings(
      tester,
      AppRoutes.settingsTab(SettingsTab.health),
      const Size(1280, 800),
    );

    expect(find.byType(HealthTab), findsOneWidget);
    expect(find.byKey(const ValueKey('settings_hub_back')), findsNothing);
    expect(tester.widget<ListTile>(row(SettingsTab.health)).selected, isTrue);
    expect(
      tester.getRect(find.byType(HealthTab)).left,
      greaterThanOrEqualTo(tester.getRect(row(SettingsTab.health)).right),
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  for (final (name, size) in [
    ('narrow', const Size(360, 640)),
    ('wide', const Size(1280, 800)),
  ]) {
    testWidgets('$name: Health stops polling once another section is shown', (
      tester,
    ) async {
      final r = await pumpSettings(
        tester,
        AppRoutes.settingsTab(SettingsTab.health),
        size,
      );
      expect(healthCalls(), 1);

      r.go(AppRoutes.settingsTab(SettingsTab.jobs));
      await tester.pumpAndSettle();

      expect(at(r), '/settings/jobs');
      expect(find.byType(HealthTab), findsNothing);
      expect(requests, contains('$apiBasePath/jobs'));

      // Past Health's 15-second interval, twice over.
      await tester.pump(const Duration(seconds: 40));
      expect(healthCalls(), 1);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('the bar refreshes the section on screen', (tester) async {
    await pumpSettings(
      tester,
      AppRoutes.settingsTab(SettingsTab.jobs),
      const Size(1280, 800),
    );
    final jobsCalls = requests.where((p) => p == '$apiBasePath/jobs').length;

    // Past the refresh debounce, which reads the wall clock.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    await tester.tap(find.byKey(const ValueKey('refresh_button')));
    await tester.pumpAndSettle();

    expect(
      requests.where((p) => p == '$apiBasePath/jobs').length,
      greaterThan(jobsCalls),
    );
    expect(healthCalls(), 0);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a section URL opens that section on a cold load', (
    tester,
  ) async {
    await pumpSettings(
      tester,
      AppRoutes.settingsTab(SettingsTab.storage),
      const Size(1280, 800),
    );

    expect(find.byType(HealthTab), findsNothing);
    expect(requests, contains('$apiBasePath/storage/devices/status'));
    expect(healthCalls(), 0);

    await tester.pumpWidget(const SizedBox());
  });
  // #4152: what moved in from the Users page and the old Settings tabs
  // renders in its section.
  for (final (tab, sections) in [
    (SettingsTab.people, ['Requests', 'People', 'Groups']),
    (SettingsTab.network, ['Remote access', 'Connected devices']),
    (SettingsTab.maintenance, ['Updates', 'Keep it running']),
  ]) {
    for (final (name, size) in [
      ('narrow', const Size(360, 640)),
      ('wide', const Size(1280, 800)),
    ]) {
      testWidgets('$name: ${tab.slug} shows ${sections.join(', ')}', (
        tester,
      ) async {
        // Tall, so the start of the tab's list is built whatever it holds.
        final r = await pumpSettings(
          tester,
          AppRoutes.settingsTab(tab),
          Size(size.width, 2000),
        );

        expect(at(r), AppRoutes.settingsTab(tab));
        for (final section in sections) {
          expect(find.text(section), findsWidgets, reason: section);
        }
        expect(
          find.byKey(ValueKey('settings_hub_content_${tab.slug}')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('a member is shown only Jobs under This Quark', (tester) async {
    settings.isAdmin.value = false;
    await pumpSettings(tester, AppRoutes.settings, const Size(390, 1400));

    expect(row(SettingsTab.jobs), findsOneWidget);
    for (final tab in quarkTabs.where((t) => t != SettingsTab.jobs)) {
      expect(row(tab), findsNothing, reason: tab.slug);
    }
    for (final tab in [
      SettingsTab.appearance,
      SettingsTab.device,
      SettingsTab.apps,
      SettingsTab.account,
      SettingsTab.about,
    ]) {
      expect(row(tab), findsOneWidget, reason: tab.slug);
    }
    expect(find.text('Applies to the whole household.'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'a member does not see Print household sheet in Settings (#5224)',
    (tester) async {
      settings.isAdmin.value = false;
      await pumpSettings(tester, AppRoutes.settings, const Size(390, 1400));

      expect(row(SettingsTab.people), findsNothing);
      expect(find.byKey(const ValueKey('household_sheet_tile')), findsNothing);
      expect(find.text('Print household sheet'), findsNothing);

      await tester.enterText(
        find.byKey(const ValueKey('settings_hub_search')),
        'household sheet',
      );
      await tester.pump();
      expect(find.text('Print household sheet'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('a member opens Jobs', (tester) async {
    settings.isAdmin.value = false;
    await pumpSettings(
      tester,
      AppRoutes.settingsTab(SettingsTab.jobs),
      const Size(390, 844),
    );

    expect(requests, contains('$apiBasePath/jobs'));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  // #2606, #2603, #2605: every one of these sections survives 200% text on a phone and a
  // desktop, loaded or failed, and every control on it is labeled and big
  // enough to hit.
  const loaded = {
    '$apiBasePath/health': {
      'healthy': false,
      'alerts': ['Disk is almost full'],
      'cpuPercent': 42.5,
      'cpuCorePercents': [40, 45, 50, 35],
      'memPercent': 61,
      'memUsedBytes': 2500000000,
      'memTotalBytes': 4000000000,
      'diskPercent': 93,
      'diskUsedBytes': 110000000000,
      'diskTotalBytes': 120000000000,
      'temperatureCelsius': 58,
      'hostname': 'quark',
    },
    '$apiBasePath/storage/devices/status': {
      'devices': [
        {
          'name': 'Internal storage',
          'devicePath': '/dev/mmcblk0',
          'mountPoint': '/',
          'fileSystem': 'ext4',
          'totalBytes': 120000000000,
          'usedBytes': 110000000000,
          'availableBytes': 10000000000,
          'isInternal': true,
          'isEnabled': true,
          'role': 'primary',
        },
      ],
    },
    '$apiBasePath/jobs': [
      {
        'id': 1,
        'kind': 'convert',
        'name': 'Converting holiday-video-from-the-beach.mov',
        'status': 'failed',
        'createdAt': '2026-10-01T10:00:00Z',
      },
    ],
  };

  // #4213: the "Where things live" card (AdminMapCard) explained the old
  // split between Settings, System and Users. No section that carried the
  // card shows it any more.
  for (final tab in [
    SettingsTab.people,
    SettingsTab.storage,
    SettingsTab.network,
  ]) {
    testWidgets('${tab.slug} no longer shows Where things live', (
      tester,
    ) async {
      responses.addAll(loaded);
      await pumpSettings(
        tester,
        AppRoutes.settingsTab(tab),
        const Size(1280, 2000),
      );

      expect(find.text('Where things live'), findsNothing);
      expect(find.byKey(const ValueKey('admin_map')), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });
  }

  // #5170: live status lines, count badges, summary card, and search on the
  // Settings hub, all backed by the single cheap /api/v1/settings/summary call.
  testWidgets('hub renders summary card, live statuses, badges, and search '
      'from one cheap summary call', (tester) async {
    await settings.setSessionToken('a-session');
    await settings.setUsername('ada');
    addTearDown(() async {
      await settings.setSessionToken(null);
      await settings.setUsername(null);
    });
    responses['$apiBasePath/settings/summary'] = {
      'healthy': true,
      'alerts': <String>[],
      'diskFreeBytes': 1200000000000,
      'diskTotalBytes': 2000000000000,
      'pendingRequests': 1,
      'activeUsers': 3,
      'protectionLevel': 'protected',
      'updateState': 'up_to_date',
    };

    final r = await pumpSettings(
      tester,
      AppRoutes.settings,
      const Size(390, 1800),
    );

    expect(requests, contains('$apiBasePath/settings/summary'));
    expect(healthCalls(), 0);
    expect(requests, isNot(contains('$apiBasePath/jobs')));
    expect(requests, isNot(contains('$apiBasePath/storage/devices/status')));

    // Summary card at the top of the list.
    expect(find.byKey(const ValueKey('settings_summary_card')), findsOneWidget);
    expect(find.text('ada'), findsOneWidget);
    expect(find.text('Your Quark is working well'), findsOneWidget);

    // Live status lines and badge on People.
    expect(find.text('1 request waiting'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('settings_hub_badge_people')),
      findsOneWidget,
    );
    expect(find.textContaining('protected'), findsOneWidget);
    expect(find.text('Up to date'), findsOneWidget);

    // Search finds a setting by name and opens its section.
    await tester.enterText(
      find.byKey(const ValueKey('settings_hub_search')),
      'contrast',
    );
    await tester.pump();
    expect(find.text('High contrast'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('settings_hub_search_result_appearance_0')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(at(r), '/settings/appearance');

    await tester.pumpWidget(const SizedBox());
  });

  for (final tab in quarkTabs) {
    for (final (state, served) in [
      ('loaded', loaded),
      ('failed', const <String, Object>{}),
    ]) {
      testLargeText('the ${tab.slug} section lays out $state', (
        tester,
        size,
      ) async {
        responses.addAll(served);
        await pumpSettings(tester, AppRoutes.settingsTab(tab), size);

        expect(tester.takeException(), isNull);
        await expectTapTargetGuidelines(tester);

        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
