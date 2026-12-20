import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/account_and_data_page.dart';
import 'package:quark/pages/cloud_import_page.dart';
import 'package:quark/pages/settings_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart';
import '../support/unreachable_quark.dart';

void main() {
  final settings = AppSettings.instance;

  setUpAll(mockSecureStorage);

  late HttpOverrides? priorOverrides;

  Future<void> reset() async {
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
    await settings.setSessionToken(null);
    settings.isAdmin.value = false;
  }

  setUp(() async {
    priorOverrides = HttpOverrides.current;
    HttpOverrides.global = UnreachableQuarkHttpOverrides();
    await reset();
    await settings.addHost(
      HostEntry(name: 'Quark', hostAddress: 'https://quark.local'),
    );
    await settings.acceptTerms();
    await settings.setSessionToken('a-session');
    await settings.setUsername('ada');
  });

  tearDown(() async {
    HttpOverrides.global = priorOverrides;
    await reset();
  });

  test('/settings/import is declared before /settings/:tab in router', () {
    final paths = router.configuration.routes
        .whereType<GoRoute>()
        .map((route) => route.path)
        .toList();

    expect(paths, contains(AppRoutes.cloudImport));
    expect(
      paths.indexOf(AppRoutes.cloudImport),
      lessThan(paths.indexOf('/settings/:tab')),
    );
  });

  testWidgets('/settings/import opens CloudImportPage without breaking tabs', (
    tester,
  ) async {
    setViewport(tester, const Size(1280, 800));
    final testRouter = GoRouter(
      initialLocation: AppRoutes.cloudImport,
      routes: [
        GoRoute(
          path: AppRoutes.cloudImport,
          builder: (_, _) => const CloudImportPage(),
        ),
        ...tabbedRoutes(
          path: AppRoutes.settings,
          tabs: SettingsTab.values,
          builder: (tab, _) => Scaffold(body: Text('settings ${tab.slug}')),
        ),
      ],
    );
    addTearDown(testRouter.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        routerConfig: testRouter,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(CloudImportPage), findsOneWidget);

    testRouter.go(AppRoutes.settingsTab(SettingsTab.general));
    await tester.pumpAndSettle();
    expect(find.text('settings general'), findsOneWidget);

    testRouter.go(AppRoutes.settingsTab(SettingsTab.account));
    await tester.pumpAndSettle();
    expect(find.text('settings account'), findsOneWidget);
  });

  testWidgets('Settings General tab drills down into CloudImportPage', (
    tester,
  ) async {
    setViewport(tester, const Size(1280, 1600));
    final testRouter = GoRouter(
      initialLocation: AppRoutes.settingsTab(SettingsTab.general),
      routes: [
        GoRoute(
          path: AppRoutes.settingsTab(SettingsTab.general),
          builder: (_, _) => const SettingsPage(tab: SettingsTab.general),
        ),
        GoRoute(
          path: AppRoutes.cloudImport,
          builder: (_, _) => const CloudImportPage(),
        ),
      ],
    );
    addTearDown(testRouter.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        routerConfig: testRouter,
      ),
    );
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    final importRow = find.byKey(const ValueKey('settings_import_cloud'));
    final list = find
        .descendant(
          of: find.byKey(const ValueKey('settings_hub_content_general')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(importRow, 200, scrollable: list);
    await tester.ensureVisible(importRow);
    await tester.pump();
    expect(importRow, findsOneWidget);

    await tester.tap(importRow);
    await tester.pumpAndSettle();
    expect(find.byType(CloudImportPage), findsOneWidget);
  });

  testWidgets('Account and data page drills down into CloudImportPage', (
    tester,
  ) async {
    setViewport(tester, const Size(1280, 800));
    final testRouter = GoRouter(
      initialLocation: AppRoutes.accountAndData,
      routes: [
        GoRoute(
          path: AppRoutes.accountAndData,
          builder: (_, _) => const AccountAndDataPage(),
        ),
        GoRoute(
          path: AppRoutes.cloudImport,
          builder: (_, _) => const CloudImportPage(),
        ),
      ],
    );
    addTearDown(testRouter.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        routerConfig: testRouter,
      ),
    );
    await tester.pumpAndSettle();

    final importRow = find.byKey(
      const ValueKey('account_and_data_import_cloud'),
    );
    expect(importRow, findsOneWidget);
    await tester.tap(importRow);
    await tester.pumpAndSettle();
    expect(find.byType(CloudImportPage), findsOneWidget);
  });
}
