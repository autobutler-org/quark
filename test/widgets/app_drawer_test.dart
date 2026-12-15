import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/models/feature_flag.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// Every top-level page opens this one drawer, so what it offers and where
/// each row goes is decided here once (#1662). Admin-only pages are offered to
/// admins only (#1928).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final settings = AppSettings.instance;
  setUpAll(mockSecureStorage);

  final scaffoldKey = GlobalKey<ScaffoldState>();

  double top(WidgetTester tester, String key) =>
      tester.getTopLeft(find.byKey(ValueKey(key))).dy;

  setUp(() async {
    settings.isAdmin.value = false;
    settings.clearApps();
    settings.clearLandingApp();
    settings.clearPinnedApps();
    await settings.setDrawerMoreAppsExpanded(false);
  });
  tearDown(() async {
    settings.isAdmin.value = false;
    settings.featureFlags.value = const [];
    settings.clearApps();
    settings.clearLandingApp();
    settings.clearPinnedApps();
    await settings.setDrawerMoreAppsExpanded(false);
  });

  Widget page(
    String name,
    QuarkDrawerSection section, {
    Future<List<String>> Function(List<String> appIds)? savePinnedApps,
  }) => Scaffold(
    key: name == 'files' ? scaffoldKey : null,
    drawer: AppDrawer(activeSection: section, savePinnedApps: savePinnedApps),
    body: Text('$name page'),
  );

  Future<void> pumpDrawer(
    WidgetTester tester, {
    Size viewport = const Size(1280, 1200),
    Future<List<String>> Function(List<String> appIds)? savePinnedApps,
  }) async {
    setViewport(tester, viewport);

    final router = GoRouter(
      initialLocation: AppRoutes.files,
      routes: [
        GoRoute(
          path: AppRoutes.files,
          builder: (_, _) => page(
            'files',
            QuarkDrawerSection.files,
            savePinnedApps: savePinnedApps,
          ),
        ),
        GoRoute(
          path: AppRoutes.photos,
          builder: (_, _) => page(
            'photos',
            QuarkDrawerSection.photos,
            savePinnedApps: savePinnedApps,
          ),
        ),
        GoRoute(
          path: AppRoutes.login,
          builder: (_, _) => const Text('login page'),
        ),
        GoRoute(
          path: AppRoutes.vault,
          builder: (_, _) => page(
            'vault',
            QuarkDrawerSection.vault,
            savePinnedApps: savePinnedApps,
          ),
        ),
        GoRoute(
          path: AppRoutes.feeds,
          builder: (_, _) => page(
            'feeds',
            QuarkDrawerSection.feeds,
            savePinnedApps: savePinnedApps,
          ),
        ),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    scaffoldKey.currentState!.openDrawer();
    await tester.pumpAndSettle();
  }

  testWidgets('offers every page to an admin and marks the current one', (
    tester,
  ) async {
    settings.isAdmin.value = true;
    await pumpDrawer(tester);

    for (final section in [
      QuarkDrawerSection.files,
      QuarkDrawerSection.photos,
      QuarkDrawerSection.music,
      QuarkDrawerSection.videos,
      QuarkDrawerSection.calendar,
      QuarkDrawerSection.slides,
      QuarkDrawerSection.docs,
      QuarkDrawerSection.sheets,
      QuarkDrawerSection.books,
      QuarkDrawerSection.feeds,
      QuarkDrawerSection.chat,
      QuarkDrawerSection.admin,
      QuarkDrawerSection.vault,
      QuarkDrawerSection.settings,
    ]) {
      expect(
        find.byKey(ValueKey('drawer_${section.name}')),
        findsOneWidget,
        reason: '${section.name} is missing',
      );
    }
    final files = tester.widget<ListTile>(
      find.descendant(
        of: find.byKey(const ValueKey('drawer_files')),
        matching: find.byType(ListTile),
      ),
    );
    expect(files.selected, isTrue);
  });

  // #4153: Files and Photos lead to the trash, and an account with no pins
  // sees every app it can open, in the order it always has.
  testWidgets('offers no Trash row and keeps the apps in order', (
    tester,
  ) async {
    await pumpDrawer(tester);

    expect(find.byKey(const ValueKey('drawer_trash')), findsNothing);
    expect(find.byKey(const ValueKey('drawer_more_apps')), findsNothing);
    final tops = [
      for (final section in AppDrawer.apps)
        top(tester, 'drawer_${section.name}'),
    ];
    expect(tops, [...tops]..sort());
  });

  testWidgets('keeps slides listed when a stored slides flag is off', (
    tester,
  ) async {
    settings.featureFlags.value = const [
      FeatureFlag(
        key: 'slides',
        label: 'Slides',
        description: '',
        enabled: false,
      ),
    ];
    await pumpDrawer(tester);
    expect(find.byKey(const ValueKey('drawer_slides')), findsOneWidget);
  });

  testWidgets('keeps admin-only pages out of a non-admin drawer', (
    tester,
  ) async {
    await pumpDrawer(tester);

    // #3461: every account has its own vault.
    expect(find.byKey(const ValueKey('drawer_vault')), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_users')), findsNothing);
    expect(find.byKey(const ValueKey('drawer_calendar')), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_slides')), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_chat')), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_settings')), findsOneWidget);
  });

  // #2046: the apps lead and the pages for looking after the Quark follow
  // under "Manage".

  testWidgets('an admin gets the Manage group below the apps', (tester) async {
    settings.isAdmin.value = true;
    await pumpDrawer(tester);

    expect(find.text('Manage'), findsOneWidget);
    expect(
      top(tester, 'drawer_group_manage'),
      greaterThan(top(tester, 'drawer_vault')),
    );
    // #4152: people are a tab of Quark admin now, with no row of their own.
    expect(find.byKey(const ValueKey('drawer_users')), findsNothing);
    for (final key in ['drawer_admin', 'drawer_settings']) {
      expect(
        top(tester, key),
        greaterThan(top(tester, 'drawer_group_manage')),
        reason: key,
      );
    }
  });

  testWidgets('a non-admin keeps the Manage group without Quark admin', (
    tester,
  ) async {
    await pumpDrawer(tester);

    expect(find.text('Manage'), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_users')), findsNothing);
    // #4151: Quark admin (Health and Storage) is admin-only.
    expect(find.byKey(const ValueKey('drawer_admin')), findsNothing);
    expect(
      top(tester, 'drawer_group_manage'),
      greaterThan(top(tester, 'drawer_books')),
    );
    expect(
      top(tester, 'drawer_settings'),
      greaterThan(top(tester, 'drawer_group_manage')),
    );
  });

  testWidgets('follows the admin flag while the drawer is open', (
    tester,
  ) async {
    await pumpDrawer(tester);
    expect(find.byKey(const ValueKey('drawer_admin')), findsNothing);

    settings.isAdmin.value = true;
    await tester.pump();
    expect(find.byKey(const ValueKey('drawer_admin')), findsOneWidget);

    // A demoted admin loses Quark admin without signing out.
    settings.isAdmin.value = false;
    await tester.pump();
    expect(find.byKey(const ValueKey('drawer_admin')), findsNothing);
  });

  testWidgets('a row goes to its page', (tester) async {
    settings.isAdmin.value = true;
    await pumpDrawer(tester);

    await tester.tap(find.byKey(const ValueKey('drawer_vault')));
    await tester.pumpAndSettle();

    expect(find.text('vault page'), findsOneWidget);
    expect(find.text('files page'), findsNothing);
  });

  testWidgets('feeds row goes to /feeds', (tester) async {
    await pumpDrawer(tester);

    await tester.tap(find.byKey(const ValueKey('drawer_feeds')));
    await tester.pumpAndSettle();

    expect(find.text('feeds page'), findsOneWidget);
    expect(find.text('files page'), findsNothing);
  });

  testWidgets('the current page closes the drawer and stays put', (
    tester,
  ) async {
    await pumpDrawer(tester);

    await tester.tap(find.byKey(const ValueKey('drawer_files')));
    await tester.pumpAndSettle();

    expect(scaffoldKey.currentState!.isDrawerOpen, isFalse);
    expect(find.text('files page'), findsOneWidget);
  });

  group('with two Quarks saved (#2230)', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await settings.load();
      await settings.addHost(
        HostEntry(name: 'Home', hostAddress: 'http://home.local'),
      );
      await settings.addHost(
        HostEntry(name: 'Cabin', hostAddress: 'http://cabin.local:8443'),
      );
      await settings.setActiveIndex(settings.hosts.length - 2);
    });

    testWidgets('picking another Quark switches to it and goes through login', (
      tester,
    ) async {
      await pumpDrawer(tester);
      expect(find.text('Home'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('drawer_host_header')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('drawer_host_${settings.hosts.length - 1}')),
      );
      await tester.pumpAndSettle();

      expect(settings.activeHost, 'http://cabin.local:8443');
      expect(find.text('login page'), findsOneWidget);
    });

    testWidgets('picking the active Quark only closes the drawer', (
      tester,
    ) async {
      await pumpDrawer(tester);
      final before = settings.activeIndex;

      await tester.tap(find.byKey(const ValueKey('drawer_host_header')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('drawer_host_$before')));
      await tester.pumpAndSettle();

      expect(settings.activeIndex, before);
      expect(scaffoldKey.currentState!.isDrawerOpen, isFalse);
      expect(find.text('files page'), findsOneWidget);
    });
  });

  group('app grant filtering (#4114)', () {
    testWidgets('hides disallowed apps and keeps Settings under Manage', (
      tester,
    ) async {
      settings.setApps([AppId.chat]);
      await pumpDrawer(tester);

      expect(find.byKey(const ValueKey('drawer_group_apps')), findsOneWidget);
      expect(find.byKey(const ValueKey('drawer_chat')), findsOneWidget);
      // Feeds requires an authenticated session without a separate AppId grant,
      // so any account with at least one granted app keeps access (#3716).
      expect(find.byKey(const ValueKey('drawer_feeds')), findsOneWidget);
      expect(find.byKey(const ValueKey('drawer_settings')), findsOneWidget);

      for (final hidden in [
        QuarkDrawerSection.files,
        QuarkDrawerSection.photos,
        QuarkDrawerSection.music,
        QuarkDrawerSection.videos,
        QuarkDrawerSection.calendar,
        QuarkDrawerSection.docs,
        QuarkDrawerSection.sheets,
        QuarkDrawerSection.slides,
        QuarkDrawerSection.books,
        QuarkDrawerSection.vault,
      ]) {
        expect(
          find.byKey(ValueKey('drawer_${hidden.name}')),
          findsNothing,
          reason: '${hidden.name} must be hidden for chat-only',
        );
      }
    });

    testWidgets('empty grants hide the Apps group and keep Manage', (
      tester,
    ) async {
      settings.setApps(const []);
      settings.isAdmin.value = true;
      await pumpDrawer(tester);

      expect(find.byKey(const ValueKey('drawer_group_apps')), findsNothing);
      for (final section in AppDrawer.apps) {
        expect(find.byKey(ValueKey('drawer_${section.name}')), findsNothing);
      }
      expect(find.byKey(const ValueKey('drawer_admin')), findsOneWidget);
      expect(find.byKey(const ValueKey('drawer_settings')), findsOneWidget);
    });

    testWidgets('photos grant shows Photos and Videos without Files or Music', (
      tester,
    ) async {
      settings.setApps([AppId.photos]);
      await pumpDrawer(tester);

      expect(find.byKey(const ValueKey('drawer_photos')), findsOneWidget);
      expect(find.byKey(const ValueKey('drawer_videos')), findsOneWidget);
      expect(find.byKey(const ValueKey('drawer_files')), findsNothing);
      expect(find.byKey(const ValueKey('drawer_music')), findsNothing);
    });

    testWidgets('live app grant changes update the drawer without sign-out', (
      tester,
    ) async {
      settings.setApps([AppId.chat]);
      await pumpDrawer(tester);
      expect(find.byKey(const ValueKey('drawer_chat')), findsOneWidget);
      expect(find.byKey(const ValueKey('drawer_docs')), findsNothing);

      settings.setApps([AppId.docs]);
      await tester.pump();
      expect(find.byKey(const ValueKey('drawer_chat')), findsNothing);
      expect(find.byKey(const ValueKey('drawer_docs')), findsOneWidget);
    });
  });

  group('pinned apps (#4662)', () {
    test('splitApps preserves no-pin behavior and empty moreApps', () {
      final split = AppDrawer.splitApps(
        grantedApps: AppId.all.toSet(),
        landingApp: null,
        pinnedApps: const [],
      );

      expect(split.apps, AppDrawer.apps);
      expect(split.moreApps, isEmpty);
    });

    test('splitApps leads with automatic landing app then pin order', () {
      final split = AppDrawer.splitApps(
        grantedApps: AppId.all.toSet(),
        landingApp: null,
        pinnedApps: const ['chat', 'calendar', 'photos'],
      );

      expect(split.apps, const [
        QuarkDrawerSection.files,
        QuarkDrawerSection.chat,
        QuarkDrawerSection.calendar,
        QuarkDrawerSection.photos,
      ]);
      expect(split.moreApps, const [
        QuarkDrawerSection.music,
        QuarkDrawerSection.videos,
        QuarkDrawerSection.docs,
        QuarkDrawerSection.sheets,
        QuarkDrawerSection.slides,
        QuarkDrawerSection.books,
        QuarkDrawerSection.feeds,
        QuarkDrawerSection.vault,
      ]);
    });

    test(
      'splitApps does not duplicate explicit landingApp when also pinned',
      () {
        final split = AppDrawer.splitApps(
          grantedApps: AppId.all.toSet(),
          landingApp: AppId.photos,
          pinnedApps: const ['photos', 'chat', 'calendar'],
        );

        expect(split.apps, const [
          QuarkDrawerSection.photos,
          QuarkDrawerSection.chat,
          QuarkDrawerSection.calendar,
        ]);
        expect(split.moreApps, isNot(contains(QuarkDrawerSection.photos)));
      },
    );

    test(
      'splitApps keeps sole pin when it matches landingApp and moves rest',
      () {
        final split = AppDrawer.splitApps(
          grantedApps: AppId.all.toSet(),
          landingApp: AppId.files,
          pinnedApps: const ['files'],
        );

        expect(split.apps, const [QuarkDrawerSection.files]);
        expect(split.moreApps, AppDrawer.apps.sublist(1));
      },
    );

    test(
      'splitApps filters revoked pins and restores default list when all are revoked',
      () {
        final partial = AppDrawer.splitApps(
          grantedApps: const {AppId.photos, AppId.chat, AppId.vault},
          landingApp: AppId.photos,
          pinnedApps: const ['files', 'vault', 'calendar'],
        );
        expect(partial.apps, const [
          QuarkDrawerSection.photos,
          QuarkDrawerSection.vault,
        ]);
        expect(partial.moreApps, const [
          QuarkDrawerSection.videos,
          QuarkDrawerSection.feeds,
          QuarkDrawerSection.chat,
        ]);

        final allRevoked = AppDrawer.splitApps(
          grantedApps: const {AppId.photos, AppId.chat},
          landingApp: AppId.photos,
          pinnedApps: const ['files', 'vault'],
        );
        expect(allRevoked.apps, const [
          QuarkDrawerSection.photos,
          QuarkDrawerSection.videos,
          QuarkDrawerSection.feeds,
          QuarkDrawerSection.chat,
        ]);
        expect(allRevoked.moreApps, isEmpty);
      },
    );

    testWidgets(
      '360x640 member with 3 pins splits drawer and persists More apps expansion across restart',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        await settings.load();
        await settings.setSessionToken('token');
        await settings.setUsername('ada');
        settings.isAdmin.value = false;
        settings.setApps(AppId.all);
        await settings.setLandingApp(null);
        await settings.setPinnedApps(const [
          AppId.photos,
          AppId.calendar,
          AppId.chat,
        ]);

        await pumpDrawer(tester, viewport: const Size(360, 640));

        expect(find.byKey(const ValueKey('drawer_files')), findsOneWidget);
        expect(find.byKey(const ValueKey('drawer_photos')), findsOneWidget);
        expect(find.byKey(const ValueKey('drawer_calendar')), findsOneWidget);
        expect(find.byKey(const ValueKey('drawer_chat')), findsOneWidget);
        expect(find.byKey(const ValueKey('drawer_more_apps')), findsOneWidget);
        expect(find.byKey(const ValueKey('drawer_music')), findsNothing);
        expect(find.byKey(const ValueKey('drawer_admin')), findsNothing);
        expect(find.byKey(const ValueKey('drawer_settings')), findsOneWidget);

        final filesTop = top(tester, 'drawer_files');
        final photosTop = top(tester, 'drawer_photos');
        final calendarTop = top(tester, 'drawer_calendar');
        final chatTop = top(tester, 'drawer_chat');
        final moreTop = top(tester, 'drawer_more_apps');
        expect(filesTop, lessThan(photosTop));
        expect(photosTop, lessThan(calendarTop));
        expect(calendarTop, lessThan(chatTop));
        expect(chatTop, lessThan(moreTop));

        await tester.tap(find.byKey(const ValueKey('drawer_more_apps')));
        await tester.pumpAndSettle();

        expect(settings.drawerMoreAppsExpanded.value, isTrue);
        expect(find.byKey(const ValueKey('drawer_music')), findsOneWidget);

        // Simulate app restart via AppSettings.load().
        await settings.load();
        expect(settings.drawerMoreAppsExpanded.value, isTrue);

        await pumpDrawer(tester, viewport: const Size(360, 640));
        expect(find.byKey(const ValueKey('drawer_music')), findsOneWidget);
      },
    );

    testWidgets(
      '360x640 admin with no pins sees every app in order and Quark admin',
      (tester) async {
        settings.isAdmin.value = true;
        settings.setApps(AppId.all);

        await pumpDrawer(tester, viewport: const Size(360, 640));

        expect(find.byKey(const ValueKey('drawer_more_apps')), findsNothing);
        final list = find
            .descendant(
              of: find.byType(AppDrawer),
              matching: find.byType(Scrollable),
            )
            .first;
        for (final section in AppDrawer.apps) {
          final key = find.byKey(ValueKey('drawer_${section.name}'));
          await tester.scrollUntilVisible(key, 50, scrollable: list);
          expect(key, findsOneWidget, reason: '${section.name} missing');
        }
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('drawer_settings')),
          50,
          scrollable: list,
        );
        expect(find.byKey(const ValueKey('drawer_admin')), findsOneWidget);
        expect(find.byKey(const ValueKey('drawer_settings')), findsOneWidget);
      },
    );

    testWidgets(
      'pinning and unpinning via menu and long-press saves and moves rows',
      (tester) async {
        final savedCalls = <List<String>>[];
        settings.setApps([AppId.files, AppId.photos, AppId.chat]);

        await pumpDrawer(
          tester,
          savePinnedApps: (ids) async {
            savedCalls.add(List<String>.from(ids));
            return ids;
          },
        );

        // Pin Photos via row menu button.
        await tester.tap(find.byKey(const ValueKey('drawer_menu_photos')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('drawer_pin_photos')));
        await tester.pumpAndSettle();

        expect(savedCalls.last, [AppId.photos]);
        expect(settings.pinnedApps.value, [AppId.photos]);
        expect(find.byKey(const ValueKey('drawer_more_apps')), findsOneWidget);

        // Expand More apps so Chat is visible, then pin Chat via long-press.
        await tester.tap(find.byKey(const ValueKey('drawer_more_apps')));
        await tester.pumpAndSettle();
        await tester.longPress(find.byKey(const ValueKey('drawer_chat')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('drawer_pin_chat')));
        await tester.pumpAndSettle();

        expect(savedCalls.last, [AppId.photos, AppId.chat]);
        expect(settings.pinnedApps.value, [AppId.photos, AppId.chat]);

        // Unpin Photos via menu button.
        await tester.tap(find.byKey(const ValueKey('drawer_menu_photos')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('drawer_unpin_photos')));
        await tester.pumpAndSettle();

        expect(savedCalls.last, [AppId.chat]);
        expect(settings.pinnedApps.value, [AppId.chat]);
      },
    );

    testWidgets('rolls back optimistic pin and shows SnackBar on save error', (
      tester,
    ) async {
      settings.setApps([AppId.files, AppId.photos, AppId.chat]);
      await settings.setPinnedApps(const [AppId.chat]);

      await pumpDrawer(
        tester,
        savePinnedApps: (_) async => throw Exception('offline'),
      );

      await tester.tap(find.byKey(const ValueKey('drawer_more_apps')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('drawer_menu_photos')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('drawer_pin_photos')));
      await tester.pumpAndSettle();

      expect(settings.pinnedApps.value, [AppId.chat]);
      expect(
        find.text(
          Errors.message(Exception('offline'), 'save your pinned apps'),
        ),
        findsOneWidget,
      );
    });
  });
}
