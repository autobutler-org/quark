import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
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
    settings.drawerOrder.value = const [];
    await settings.setDrawerMoreAppsExpanded(false);
  });
  tearDown(() async {
    settings.isAdmin.value = false;
    settings.featureFlags.value = const [];
    settings.clearApps();
    settings.clearLandingApp();
    settings.clearPinnedApps();
    settings.drawerOrder.value = const [];
    await settings.setDrawerMoreAppsExpanded(false);
  });

  Widget page(
    String name,
    QuarkDrawerSection section, {
    Future<List<String>> Function(List<String> appIds)? savePinnedApps,
    Future<void> Function(List<String> names)? saveDrawerOrder,
  }) => Scaffold(
    key: name == 'files' ? scaffoldKey : null,
    drawer: AppDrawer(
      activeSection: section,
      savePinnedApps: savePinnedApps,
      saveDrawerOrder: saveDrawerOrder,
    ),
    body: Text('$name page'),
  );

  Future<void> pumpDrawer(
    WidgetTester tester, {
    Size viewport = const Size(1280, 1200),
    Future<List<String>> Function(List<String> appIds)? savePinnedApps,
    Future<void> Function(List<String> names)? saveDrawerOrder,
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
            saveDrawerOrder: saveDrawerOrder,
          ),
        ),
        GoRoute(
          path: AppRoutes.photos,
          builder: (_, _) => page(
            'photos',
            QuarkDrawerSection.photos,
            savePinnedApps: savePinnedApps,
            saveDrawerOrder: saveDrawerOrder,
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
            saveDrawerOrder: saveDrawerOrder,
          ),
        ),
        GoRoute(
          path: AppRoutes.feeds,
          builder: (_, _) => page(
            'feeds',
            QuarkDrawerSection.feeds,
            savePinnedApps: savePinnedApps,
            saveDrawerOrder: saveDrawerOrder,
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

  testWidgets('keeps admin-only pages out of a non-admin drawer', (
    tester,
  ) async {
    await pumpDrawer(tester);

    // #3461: every account has its own vault.
    expect(find.byKey(const ValueKey('drawer_vault')), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_calendar')), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_slides')), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_chat')), findsOneWidget);
    expect(find.text('Manage'), findsOneWidget);
    // #5166: Quark admin is part of Settings, with no row of its own.
    expect(find.byKey(const ValueKey('drawer_admin')), findsNothing);
    expect(find.byKey(const ValueKey('drawer_users')), findsNothing);
    expect(find.byKey(const ValueKey('drawer_settings')), findsOneWidget);
  });

  // #2046: the apps lead and the pages for looking after the Quark follow
  // under "Manage".
  testWidgets('an admin gets Settings alone under Manage', (tester) async {
    settings.isAdmin.value = true;
    await pumpDrawer(tester);

    expect(find.text('Manage'), findsOneWidget);
    // #4152, #5166: people and the rest of the Quark's upkeep are sections
    // of Settings, with no rows of their own, for an admin either.
    expect(find.byKey(const ValueKey('drawer_users')), findsNothing);
    expect(find.byKey(const ValueKey('drawer_admin')), findsNothing);
    expect(find.byKey(const ValueKey('drawer_settings')), findsOneWidget);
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

  // An app added to the drawer without a grant of its own has no switch in
  // Settings > People (#5325).
  test('every drawer app has its own grant, route and switch', () {
    for (final section in AppDrawer.apps) {
      final id = AppDrawer.appIdForSection(section);
      expect(id, isNotNull, reason: '${section.name} has no app id');
      expect(AppDrawer.sectionForAppId(id!), section);
      expect(AppDrawer.isSectionAllowed(section, {id}), isTrue);
      expect(
        AppDrawer.isSectionAllowed(section, AppId.all.toSet()..remove(id)),
        isFalse,
        reason: '${section.name} shows without its own grant',
      );
      expect(requiredAppsForRoute(AppDrawer.routeFor(section)), {id});
      expect(landingRouteFor([id]), AppDrawer.routeFor(section));
      final grantable = GrantableApp.byId(id);
      expect(grantable?.label, section.label);
      expect(grantable?.icon, section.icon);
    }
    expect(AppId.all, GrantableApp.allIds);
    expect(AppId.all, hasLength(AppDrawer.apps.length));
  });

  group('app grant filtering (#4114)', () {
    testWidgets('hides disallowed apps and keeps Settings under Manage', (
      tester,
    ) async {
      settings.setApps([AppId.chat]);
      await pumpDrawer(tester);

      expect(find.byKey(const ValueKey('drawer_group_apps')), findsOneWidget);
      expect(find.byKey(const ValueKey('drawer_chat')), findsOneWidget);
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
        QuarkDrawerSection.feeds,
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
      expect(find.byKey(const ValueKey('drawer_settings')), findsOneWidget);
    });

    testWidgets(
      'photos grant shows Photos alone, without Videos, Files or Music',
      (tester) async {
        settings.setApps([AppId.photos]);
        await pumpDrawer(tester);

        expect(find.byKey(const ValueKey('drawer_photos')), findsOneWidget);
        expect(find.byKey(const ValueKey('drawer_videos')), findsNothing);
        expect(find.byKey(const ValueKey('drawer_files')), findsNothing);
        expect(find.byKey(const ValueKey('drawer_music')), findsNothing);
      },
    );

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

  /// Right-clicks the row for [name] and picks the menu item keyed [item].
  Future<void> pickFromMenu(
    WidgetTester tester,
    String name,
    String item,
  ) async {
    await tester.tap(
      find.byKey(ValueKey('drawer_$name')),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(item)));
    await tester.pumpAndSettle();
  }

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
        expect(partial.moreApps, const [QuarkDrawerSection.chat]);

        final allRevoked = AppDrawer.splitApps(
          grantedApps: const {AppId.photos, AppId.chat},
          landingApp: AppId.photos,
          pinnedApps: const ['files', 'vault'],
        );
        expect(allRevoked.apps, const [
          QuarkDrawerSection.photos,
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
      '360x640 admin with no pins sees every app in order and Settings',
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
        expect(find.byKey(const ValueKey('drawer_settings')), findsOneWidget);
      },
    );

    testWidgets('right-click pins and unpins, saves and moves rows', (
      tester,
    ) async {
      final savedCalls = <List<String>>[];
      settings.setApps([AppId.files, AppId.photos, AppId.chat]);

      await pumpDrawer(
        tester,
        savePinnedApps: (ids) async {
          savedCalls.add(List<String>.from(ids));
          return ids;
        },
      );

      await pickFromMenu(tester, 'photos', 'drawer_pin_photos');
      expect(savedCalls.last, [AppId.photos]);
      expect(settings.pinnedApps.value, [AppId.photos]);
      expect(find.byKey(const ValueKey('drawer_more_apps')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('drawer_more_apps')));
      await tester.pumpAndSettle();
      await pickFromMenu(tester, 'chat', 'drawer_pin_chat');
      expect(savedCalls.last, [AppId.photos, AppId.chat]);

      await pickFromMenu(tester, 'photos', 'drawer_unpin_photos');
      expect(savedCalls.last, [AppId.chat]);
      expect(settings.pinnedApps.value, [AppId.chat]);
    });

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
      await pickFromMenu(tester, 'photos', 'drawer_pin_photos');

      expect(settings.pinnedApps.value, [AppId.chat]);
      expect(
        find.text(
          Errors.message(Exception('offline'), 'save your pinned apps'),
        ),
        findsOneWidget,
      );
    });
  });

  group('reordering (#5264)', () {
    const files = QuarkDrawerSection.files;
    const photos = QuarkDrawerSection.photos;
    const music = QuarkDrawerSection.music;
    const chat = QuarkDrawerSection.chat;

    /// Holds the row for [name] and drags it by [rows] rows.
    Future<void> drag(WidgetTester tester, String name, double rows) async {
      final row = find.byKey(ValueKey('drawer_$name'));
      final height = tester.getSize(row).height;
      final gesture = await tester.startGesture(tester.getCenter(row));
      await tester.pump(const Duration(milliseconds: 850));
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(Offset(0, height * rows / 10));
        await tester.pump(const Duration(milliseconds: 20));
      }
      await gesture.up();
      await tester.pumpAndSettle();
    }

    test('orderedApps skips unknown names and adds the ones left out', () {
      expect(AppDrawer.orderedApps(const []), AppDrawer.apps);
      expect(AppDrawer.orderedApps(const ['music', 'new-app', 'settings']), [
        music,
        for (final section in AppDrawer.apps)
          if (section != music) section,
      ]);
    });

    test('reorderedNames leaves an app the drawer hid where it was', () {
      final names = AppDrawer.reorderedNames(const [], [music, files]);

      expect(names.take(4), ['music', 'photos', 'files', 'videos']);
      expect(names, hasLength(AppDrawer.apps.length));
    });

    test('reorderedPins pins the opening app only once it stops leading', () {
      List<String> pins(
        List<QuarkDrawerSection> moved,
        List<String> pinnedApps,
      ) => AppDrawer.reorderedPins(
        moved,
        pinnedApps: pinnedApps,
        landingAppId: AppId.files,
      );

      expect(pins([files, chat, photos], const ['photos', 'chat']), [
        'chat',
        'photos',
      ]);
      expect(pins([photos, files, chat], const ['photos', 'chat']), [
        'photos',
        'files',
        'chat',
      ]);
      expect(pins([files, photos], const ['photos', 'files']), [
        'files',
        'photos',
      ]);
    });

    test('splitApps puts a pinned opening app where its pin is', () {
      final split = AppDrawer.splitApps(
        grantedApps: AppId.all.toSet(),
        landingApp: AppId.files,
        pinnedApps: const ['photos', 'files'],
        drawerOrder: const ['vault', 'music'],
      );

      expect(split.apps, [photos, files]);
      expect(split.moreApps.take(2), [QuarkDrawerSection.vault, music]);
    });

    testWidgets('with no pins, any app can lead and nothing gets pinned', (
      tester,
    ) async {
      final saved = <List<String>>[];
      settings.setApps(AppId.all);
      await pumpDrawer(
        tester,
        savePinnedApps: (_) async => fail('nothing was pinned'),
        saveDrawerOrder: (names) async {
          saved.add(names);
          await settings.setDrawerOrder(names);
        },
      );

      await drag(tester, 'music', -2.2);

      expect(saved.single.take(3), ['music', 'files', 'photos']);
      expect(
        top(tester, 'drawer_music'),
        lessThan(top(tester, 'drawer_files')),
      );
      expect(find.byKey(const ValueKey('drawer_more_apps')), findsNothing);
    });

    testWidgets('with pins, moving a top app saves the pin order', (
      tester,
    ) async {
      final saved = <List<String>>[];
      settings.setApps(AppId.all);
      await settings.setPinnedApps(const [AppId.photos, AppId.chat]);
      await pumpDrawer(
        tester,
        savePinnedApps: (ids) async {
          saved.add(ids);
          return ids;
        },
        saveDrawerOrder: (_) async => fail('only the pins moved'),
      );

      await drag(tester, 'files', 1.2);

      expect(saved, [
        [AppId.photos, AppId.files, AppId.chat],
      ]);
      expect(
        top(tester, 'drawer_photos'),
        lessThan(top(tester, 'drawer_files')),
      );
    });

    testWidgets('the order belongs to the account and survives a restart', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      await settings.load();
      await settings.setSessionToken('token');
      await settings.setUsername('ada');
      await settings.setDrawerOrder(const ['music', 'files']);

      await settings.load();
      expect(settings.drawerOrder.value, ['music', 'files']);

      await settings.setUsername('grace');
      expect(settings.drawerOrder.value, isEmpty);
      await settings.setUsername('ada');
      expect(settings.drawerOrder.value, ['music', 'files']);
    });
  });
}
