import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/models/feature_flag.dart';
import 'package:quark/pages/account_and_data_page.dart';
import 'package:quark/pages/privacy_page.dart';
import 'package:quark/pages/settings_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/text_scale.dart';
import '../support/unreachable_quark.dart';
import '../support/secure_storage.dart';

/// #2606, #2603, #2605: every Settings tab, and the account and data page it
/// drills into, survives 200% text on a phone and a desktop, top to bottom,
/// and every control on them is labeled and big enough to hit.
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
    settings.featureFlags.value = const [];
    settings.clearApps();
    settings.clearLandingApp();
    settings.clearPinnedApps();
    await settings.setDrawerMoreAppsExpanded(false);
  }

  setUp(() async {
    priorOverrides = HttpOverrides.current;
    HttpOverrides.global = UnreachableQuarkHttpOverrides();
    await reset();
    // Signed in as an admin with a feature flag on, so every row is on screen.
    await settings.addHost(
      HostEntry(name: 'Quark', hostAddress: 'https://quark.local'),
    );
    await settings.setSessionToken('a-session');
    await settings.setUsername('ada');
    settings.isAdmin.value = true;
    settings.featureFlags.value = const [
      FeatureFlag(
        key: 'notes',
        label: 'Notes',
        description: 'Hides Notes; stored notes are kept.',
        enabled: true,
      ),
    ];
  });

  tearDown(() async {
    HttpOverrides.global = priorOverrides;
    await reset();
  });

  /// Pumps [page] far enough for every Quark-bound load to fail. Settings
  /// never settles, since the SBOM spinner keeps turning.
  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: page,
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  /// Checks the screen, then scrolls the page's list half a screen at a time
  /// and checks again, so rows a lazy list has not built yet are checked too.
  ///
  /// Only holds in a test that starts with semantics off, as [testLargeText]
  /// does: rows of a card taller than the list keep the clip of the previous
  /// stop in a semantics tree that outlives the scroll (#5171).
  Future<void> expectWholePageAccessible(WidgetTester tester) async {
    // On Settings, the open section's list and not the list of sections
    // beside it.
    final section = find.byWidgetPredicate((widget) {
      final key = widget.key;
      return key is ValueKey<String> &&
          key.value.startsWith('settings_hub_content_');
    });
    final list = find
        .descendant(
          of: section.evaluate().isEmpty ? find.byType(ListView) : section,
          matching: find.byType(Scrollable),
        )
        .first;
    while (true) {
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
      final position = tester.state<ScrollableState>(list).position;
      if (position.pixels >= position.maxScrollExtent) break;
      position.jumpTo(position.pixels + position.viewportDimension * 0.5);
      await tester.pump();
    }
  }

  const tabMarkers = {
    SettingsTab.appearance: 'High contrast',
    SettingsTab.device: 'Backend hosts',
    SettingsTab.notifications: 'In-app notifications',
    SettingsTab.apps: 'Calendar opens on',
    SettingsTab.account: 'Sign out',
    SettingsTab.about: 'Software Bill of Materials',
  };

  // The sections for the whole Quark lay out in
  // `settings_quark_sections_test.dart`.
  for (final tab in tabMarkers.keys) {
    testLargeText('the ${tab.slug} section lays out', (tester, _) async {
      await pumpPage(tester, SettingsPage(tab: tab, onTabSelected: (_) {}));
      await expectWholePageAccessible(tester);
      await tester.scrollUntilVisible(
        find.text(tabMarkers[tab]!),
        -200,
        scrollable: find
            .descendant(
              of: find.byKey(ValueKey('settings_hub_content_${tab.slug}')),
              matching: find.byType(Scrollable),
            )
            .first,
        // The general section on a phone is over 50 drags, the default, long.
        maxScrolls: 200,
      );
      expect(find.text(tabMarkers[tab]!), findsOneWidget);
      for (final other in tabMarkers.keys.where((t) => t != tab)) {
        expect(find.text(tabMarkers[other]!), findsNothing);
      }
    });
  }

  testLargeText('account and data lays out', (tester, _) async {
    await pumpPage(tester, const AccountAndDataPage());
    await expectWholePageAccessible(tester);
  });

  testWidgets(
    'Apps tab persists pinned apps on 200 and rolls back with error on failure',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final requests = <http.Request>[];
      var shouldFail = false;
      sharedHttpClientFactory = () => MockClient((request) async {
        requests.add(request);
        if (request.url.path == '$apiBasePath/users/me/landing-app') {
          if (shouldFail) {
            return http.Response(
              jsonEncode({'error': 'app is not enabled on your account'}),
              400,
            );
          }
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({'pinnedApps': body['pinnedApps']}),
            200,
          );
        }
        if (request.url.path == '$apiBasePath/auth/sessions') {
          return http.Response('[]', 200);
        }
        return http.Response('{"packages":[]}', 200);
      });
      resetSharedHttpClient();
      addTearDown(() {
        resetSharedHttpClient();
        sharedHttpClientFactory = buildLocalTrustHttpClient;
      });

      settings.setApps([AppId.files, AppId.photos, AppId.chat]);
      await settings.setPinnedApps(const []);

      await pumpPage(
        tester,
        SettingsPage(tab: SettingsTab.apps, onTabSelected: (_) {}),
      );

      final photosSwitch = find.byKey(
        const ValueKey('settings_pinned_apps_photos'),
      );
      await tester.ensureVisible(photosSwitch);
      await tester.pump();
      await tester.tap(photosSwitch);
      await tester.pumpAndSettle();

      final saveCalls = requests
          .where((r) => r.url.path == '$apiBasePath/users/me/landing-app')
          .toList();
      expect(saveCalls, hasLength(1));
      expect(jsonDecode(saveCalls.single.body), {
        'pinnedApps': ['photos'],
      });
      expect(settings.pinnedApps.value, ['photos']);

      shouldFail = true;
      final chatSwitch = find.byKey(
        const ValueKey('settings_pinned_apps_chat'),
      );
      await tester.ensureVisible(chatSwitch);
      await tester.pump();
      await tester.tap(chatSwitch);
      await tester.pumpAndSettle();

      expect(settings.pinnedApps.value, ['photos']);
      expect(
        find.text(
          Errors.message(
            const MessageException('app is not enabled on your account'),
            'save your pinned apps',
          ),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('About tab Privacy Policy row navigates to /privacy', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    String? landed;
    final testRouter = GoRouter(
      initialLocation: AppRoutes.settingsTab(SettingsTab.about),
      routes: [
        ...settingsRoutes,
        GoRoute(
          path: AppRoutes.privacy,
          builder: (_, state) {
            landed = state.uri.toString();
            return PrivacyPage(
              initialSection:
                  state.uri.queryParameters[AppRoutes.privacySectionParam],
            );
          },
        ),
      ],
    );
    addTearDown(testRouter.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        routerConfig: testRouter,
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }

    final privacyRow = find.byKey(const ValueKey('settings_privacy_policy'));
    await tester.ensureVisible(privacyRow);
    await tester.tap(privacyRow);
    await tester.pumpAndSettle();

    expect(find.byType(PrivacyPage), findsOneWidget);
    expect(landed, AppRoutes.privacy);
  });
}
