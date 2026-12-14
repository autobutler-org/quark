import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/models/feature_flag.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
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

  setUp(() => settings.isAdmin.value = false);
  tearDown(() {
    settings.isAdmin.value = false;
    settings.featureFlags.value = const [];
  });

  Widget page(String name, QuarkDrawerSection section) => Scaffold(
    key: name == 'files' ? scaffoldKey : null,
    drawer: AppDrawer(activeSection: section),
    body: Text('$name page'),
  );

  Future<void> pumpDrawer(WidgetTester tester) async {
    // Tall enough that the drawer's lazy list builds every row.
    setViewport(tester, const Size(1280, 1200));

    final router = GoRouter(
      initialLocation: AppRoutes.files,
      routes: [
        GoRoute(
          path: AppRoutes.files,
          builder: (_, _) => page('files', QuarkDrawerSection.files),
        ),
        GoRoute(
          path: AppRoutes.photos,
          builder: (_, _) => page('photos', QuarkDrawerSection.photos),
        ),
        GoRoute(
          path: AppRoutes.login,
          builder: (_, _) => const Text('login page'),
        ),
        GoRoute(
          path: AppRoutes.vault,
          builder: (_, _) => page('vault', QuarkDrawerSection.vault),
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
}
