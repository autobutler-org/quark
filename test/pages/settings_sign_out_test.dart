import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/settings_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;
import '../support/unreachable_quark.dart';

/// #4114: signing out from Settings leaves directly for [AppRoutes.login]
/// rather than traveling through `/files`.
void main() {
  final settings = AppSettings.instance;

  setUpAll(mockSecureStorage);

  late HttpOverrides? priorOverrides;

  setUp(() async {
    priorOverrides = HttpOverrides.current;
    HttpOverrides.global = UnreachableQuarkHttpOverrides();
    SharedPreferences.setMockInitialValues({});
    await settings.load();
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
    await settings.addHost(
      HostEntry(name: 'Quark', hostAddress: 'https://quark.local'),
    );
    await settings.setSessionToken('a-token');
    await settings.setUsername('ada');
    settings.setApps([AppId.chat]);

    final client = MockClient((request) async {
      if (request.url.path == '/api/v0/auth/sessions') {
        return http.Response('[]', 200);
      }
      return http.Response('{}', 200);
    });
    authHttpClientFactory = () => client;
    sharedHttpClientFactory = () => client;
    resetSharedHttpClient();
  });

  tearDown(() async {
    HttpOverrides.global = priorOverrides;
    authHttpClientFactory = () => sharedHttpClient;
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    resetSharedHttpClient();
    settings.clearApps();
    await settings.setSessionToken(null);
  });

  testWidgets('sign out goes straight to login without visiting files', (
    tester,
  ) async {
    setViewport(tester, const Size(1280, 900));
    var filesVisited = false;
    final router = GoRouter(
      initialLocation: AppRoutes.settingsTab(SettingsTab.account),
      routes: [
        ...tabbedRoutes(
          path: AppRoutes.settings,
          tabs: SettingsTab.values,
          builder: (tab, onTabSelected) =>
              SettingsPage(tab: tab, onTabSelected: onTabSelected),
        ),
        GoRoute(
          path: AppRoutes.login,
          builder: (_, _) => const Scaffold(body: Text('login page')),
        ),
        GoRoute(
          path: AppRoutes.files,
          builder: (_, _) {
            filesVisited = true;
            return const Scaffold(body: Text('files page'));
          },
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        routerConfig: router,
      ),
    );
    await tester.pump();
    await tester.pump();

    final signOutRow = find.text('Sign out').first;
    await tester.ensureVisible(signOutRow);
    await tester.tap(signOutRow);
    await tester.pumpAndSettle();

    // Confirm in the alert dialog.
    await tester.tap(find.widgetWithText(FilledButton, 'Sign out'));
    await tester.pumpAndSettle();

    expect(find.text('login page'), findsOneWidget);
    expect(filesVisited, isFalse);
    expect(settings.sessionToken, isNull);
  });
}
