import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/pages/admin_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/widgets/system/health_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/tap_target_guidelines.dart' show setViewport;
import '../support/text_scale.dart';

/// The Quark admin page (#2351, System until #4213): the whole Quark as tabs
/// of one page, each at its own URL. #4152 brought in People, Network and Maintenance from the Users
/// page and Settings; a member is shown only Jobs.
void main() {
  final settings = AppSettings.instance;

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
    settings.isAdmin.value = false;
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    await clearHosts();
  });

  Future<GoRouter> pumpAdmin(
    WidgetTester tester,
    String location,
    Size size,
  ) async {
    setViewport(tester, size);

    final r = GoRouter(
      initialLocation: location,
      routes: tabbedRoutes(
        path: AppRoutes.admin,
        tabs: AdminTab.values,
        builder: (tab, onTabSelected) =>
            AdminPage(tab: tab, onTabSelected: onTabSelected),
      ),
    );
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

  int healthCalls() => requests.where((p) => p == '/api/v0/health').length;

  for (final (name, size) in [
    ('narrow', const Size(360, 640)),
    ('wide', const Size(1280, 800)),
  ]) {
    testWidgets('$name: /admin opens on Health under one Quark admin bar', (
      tester,
    ) async {
      final r = await pumpAdmin(tester, AppRoutes.admin, size);

      expect(at(r), '/admin/health');
      expect(find.text('Quark admin'), findsOneWidget);
      // One line says whose settings these are (#4213).
      expect(
        find.text(
          'Everything here changes the Quark for the whole household. '
          'Your own settings are under Settings.',
        ),
        findsOneWidget,
      );
      for (final tab in AdminTab.values) {
        expect(find.byKey(ValueKey('tab_${tab.slug}')), findsOneWidget);
      }
      expect(find.byType(HealthTab), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Disposing the page stops its refresh timers.
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$name: Health stops polling once another tab is shown', (
      tester,
    ) async {
      final r = await pumpAdmin(
        tester,
        AppRoutes.adminTab(AdminTab.health),
        size,
      );
      expect(healthCalls(), 1);

      // Six tabs scroll sideways on a phone, so Jobs is brought into view.
      await tester.ensureVisible(find.byKey(const ValueKey('tab_jobs')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tab_jobs')));
      await tester.pumpAndSettle();

      expect(at(r), '/admin/jobs');
      expect(find.byType(HealthTab), findsNothing);
      expect(requests, contains('/api/v0/jobs'));

      // Past Health's 15-second interval, twice over.
      await tester.pump(const Duration(seconds: 40));
      expect(healthCalls(), 1);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('the bar refreshes the tab on screen', (tester) async {
    await pumpAdmin(
      tester,
      AppRoutes.adminTab(AdminTab.jobs),
      const Size(1280, 800),
    );
    final jobsCalls = requests.where((p) => p == '/api/v0/jobs').length;

    // Past the refresh debounce, which reads the wall clock.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    await tester.tap(find.byKey(const ValueKey('refresh_button')));
    await tester.pumpAndSettle();

    expect(
      requests.where((p) => p == '/api/v0/jobs').length,
      greaterThan(jobsCalls),
    );
    expect(healthCalls(), 0);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a tab URL opens that tab on a cold load', (tester) async {
    await pumpAdmin(
      tester,
      AppRoutes.adminTab(AdminTab.storage),
      const Size(1280, 800),
    );

    expect(find.byType(HealthTab), findsNothing);
    expect(requests, contains('/api/v0/storage/devices/status'));
    expect(healthCalls(), 0);

    await tester.pumpWidget(const SizedBox());
  });
  // #4152: what moved in from the Users page and Settings renders in its new
  // tab, and the six tabs scroll on a phone with the open one in view.
  for (final (tab, sections) in [
    (AdminTab.people, ['Requests', 'People', 'Groups']),
    (AdminTab.network, ['Remote access', 'Connected devices']),
    (AdminTab.maintenance, ['Updates', 'Keep it running']),
  ]) {
    for (final (name, size) in [
      ('narrow', const Size(360, 640)),
      ('wide', const Size(1280, 800)),
    ]) {
      testWidgets('$name: ${tab.slug} shows ${sections.join(', ')}', (
        tester,
      ) async {
        // Tall, so the start of the tab's list is built whatever it holds.
        final r = await pumpAdmin(
          tester,
          AppRoutes.adminTab(tab),
          Size(size.width, 2000),
        );

        expect(at(r), AppRoutes.adminTab(tab));
        for (final section in sections) {
          expect(find.text(section), findsWidgets, reason: section);
        }
        final shown = tester.getRect(find.byKey(ValueKey('tab_${tab.slug}')));
        final bar = tester.getRect(find.byType(TabBar));
        expect(shown.left, greaterThanOrEqualTo(bar.left));
        expect(shown.right, lessThanOrEqualTo(bar.right));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('a member is shown only the Jobs tab', (tester) async {
    settings.isAdmin.value = false;
    await pumpAdmin(
      tester,
      AppRoutes.adminTab(AdminTab.jobs),
      const Size(390, 844),
    );

    expect(find.byKey(const ValueKey('tab_jobs')), findsOneWidget);
    for (final tab in AdminTab.values.where((t) => t != AdminTab.jobs)) {
      expect(find.byKey(ValueKey('tab_${tab.slug}')), findsNothing);
    }
    expect(requests, contains('/api/v0/jobs'));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  // #2606, #2603, #2605: every tab survives 200% text on a phone and a
  // desktop, loaded or failed, and every control on it is labeled and big
  // enough to hit.
  const loaded = {
    '/api/v0/health': {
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
    '/api/v0/storage/devices/status': {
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
    '/api/v0/jobs': [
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
  // split between Settings, System and Users. The page now says what it is
  // in one line, so no tab that carried the card shows it any more.
  for (final tab in [AdminTab.people, AdminTab.storage, AdminTab.network]) {
    testWidgets('${tab.slug} no longer shows Where things live', (
      tester,
    ) async {
      responses.addAll(loaded);
      await pumpAdmin(tester, AppRoutes.adminTab(tab), const Size(1280, 2000));

      expect(find.text('Where things live'), findsNothing);
      expect(find.byKey(const ValueKey('admin_map')), findsNothing);
      expect(
        find.byKey(const ValueKey('admin_household_note')),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final tab in AdminTab.values) {
    for (final (state, served) in [
      ('loaded', loaded),
      ('failed', const <String, Object>{}),
    ]) {
      testLargeText('the ${tab.slug} tab lays out $state', (
        tester,
        size,
      ) async {
        responses.addAll(served);
        await pumpAdmin(tester, AppRoutes.adminTab(tab), size);

        expect(tester.takeException(), isNull);
        await expectTapTargetGuidelines(tester);

        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
