// cspell:ignore gcode
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/models/trash_item.dart';
import 'package:quark/pages/chat_page.dart';
import 'package:quark/pages/login_page.dart';
import 'package:quark/pages/recover_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';

import 'support/fake_chat.dart';
import 'support/secure_storage.dart';

import 'support/tap_target_guidelines.dart' show setViewport;

void main() {
  group('AppRoutes.encodeFilePath', () {
    test('leaves an ordinary path untouched', () {
      expect(
        AppRoutes.encodeFilePath('photos/2024/beach.jpg'),
        'photos/2024/beach.jpg',
      );
    });

    test('strips leading slashes', () {
      expect(AppRoutes.encodeFilePath('/photos/beach.jpg'), 'photos/beach.jpg');
    });

    test('encodes spaces but keeps the separators', () {
      expect(
        AppRoutes.encodeFilePath('my folder/my doc.qdoc'),
        'my%20folder/my%20doc.qdoc',
      );
    });

    test('encodes a literal percent so it survives one decode', () {
      expect(
        AppRoutes.encodeFilePath('holiday 100%.qdoc'),
        'holiday%20100%25.qdoc',
      );
    });

    test('is empty for the root', () {
      expect(AppRoutes.encodeFilePath('/'), '');
      expect(AppRoutes.encodeFilePath(''), '');
    });
  });

  group('route builders emit URLs go_router can echo back verbatim', () {
    // #1604: these were built by raw interpolation, so a name with a space
    // produced '/files/my doc.qdoc' while the live location read
    // '/files/my%20doc.qdoc'. Every site comparing the two mismatched.
    for (final name in const [
      'plain.qdoc',
      'my doc.qdoc',
      'holiday 100%.qdoc',
      'a+b.qdoc',
      'note#1.qdoc',
    ]) {
      test('filesPath round-trips [$name]', () {
        final built = AppRoutes.filesPath('/folder/$name');
        expect(
          Uri.parse(built).toString(),
          built,
          reason: 'built route must already be in canonical URL form',
        );
      });
    }

    test('docFile, sheetFile and plaintextEditorPath encode too', () {
      expect(AppRoutes.docFile('/my doc.qdoc'), '/docs/my%20doc.qdoc');
      expect(
        AppRoutes.sheetFile('/my sheet.qsheet'),
        '/sheets/my%20sheet.qsheet',
      );
      expect(
        AppRoutes.plaintextEditorPath('/my notes.txt'),
        '/edit/my%20notes.txt',
      );
      expect(
        AppRoutes.plaintextEditorPath(
          'a.log',
          serial: 's1',
          from: '/code/a.log',
        ),
        '/edit/a.log?serial=s1&from=/code/a.log',
      );
    });

    test('slideFile encodes the path and carries the serial', () {
      expect(
        AppRoutes.slideFile('/my deck.qslide'),
        '/slides/my%20deck.qslide',
      );
      expect(
        AppRoutes.slideFile('talks/q1.qslide', serial: 's 1'),
        '/slides/talks/q1.qslide?serial=s+1',
      );
      expect(
        AppRoutes.slideFile('talks/q1.qslide', serial: 's 1', slide: 3),
        '/slides/talks/q1.qslide?serial=s+1&slide=3',
      );
    });

    test('an editor URL carries where it was opened from (#2403)', () {
      expect(
        AppRoutes.docFile('a/q1.qdoc', from: AppRoutes.docs),
        '/docs/a/q1.qdoc?from=/docs',
      );
      expect(
        AppRoutes.sheetFile('a/b.qsheet', serial: 's1', from: '/files/my docs'),
        '/sheets/a/b.qsheet?serial=s1&from=/files/my+docs',
      );
      expect(
        AppRoutes.slideFile('a/deck.qslide', slide: 2, from: AppRoutes.files),
        '/slides/a/deck.qslide?slide=2&from=/files',
      );
      expect(
        AppRoutes.slidePresent('a/deck.qslide', from: AppRoutes.slides),
        '/slides/a/deck.qslide/present?from=/slides',
      );
      // #1678: a viewer carries it too, so a book closes back to Books.
      expect(
        AppRoutes.viewFilePath('a b/novel.epub', from: AppRoutes.books),
        '/view/a%20b/novel.epub?from=/books',
      );
      expect(
        AppRoutes.viewFilePath('a/novel.epub', serial: 's1', from: '/books'),
        '/view/a/novel.epub?serial=s1&from=/books',
      );
      expect(AppRoutes.viewFilePath('a/novel.epub'), '/view/a/novel.epub');
    });

    test('an origin with a query of its own survives the trip', () {
      const origin = '/files/my docs?serial=s 1&sort=name#top';
      final url = Uri.parse(AppRoutes.docFile('a/q1.qdoc', from: origin));
      expect(url.queryParameters, {AppRoutes.editorFromParam: origin});
      expect(url.fragment, isEmpty);
    });

    test('feedsRoute builds bare /feeds or /feeds?feedId=<id>', () {
      expect(AppRoutes.feedsRoute(), '/feeds');
      expect(AppRoutes.feedsRoute(feedId: 42), '/feeds?feedId=42');
    });
  });

  group('AppRoutes.canonicalRoute', () {
    test('makes an unencoded route compare equal to the live location', () {
      expect(
        AppRoutes.canonicalRoute('/files/my doc.qdoc'),
        AppRoutes.canonicalRoute('/files/my%20doc.qdoc'),
      );
    });

    test('returns the input unchanged when it will not parse', () {
      expect(AppRoutes.canonicalRoute('http://[::bad'), 'http://[::bad');
    });
  });

  group('/files/:path delivers the real path to FileBrowserPage', () {
    Future<String?> pathSeenFor(WidgetTester tester, String location) async {
      String? seen;
      final router = GoRouter(
        initialLocation: '/files',
        routes: [
          GoRoute(
            path: AppRoutes.files,
            builder: (_, _) => const Scaffold(body: Text('root')),
            routes: [
              GoRoute(
                path: ':path(.*)',
                builder: (_, state) {
                  // Mirrors the real builder: go_router already decodes.
                  seen = state.pathParameters['path'];
                  return Scaffold(body: Text('leaf:$seen'));
                },
              ),
            ],
          ),
        ],
      );
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      router.go(location);
      await tester.pumpAndSettle();
      return seen;
    }

    testWidgets('a name with a space arrives decoded exactly once', (
      tester,
    ) async {
      final seen = await pathSeenFor(
        tester,
        AppRoutes.filesPath('/my doc.qdoc'),
      );
      expect(seen, '/my doc.qdoc');
    });

    // Decoding a second time threw FormatException on any name with a '%'.
    testWidgets('a name with a percent sign does not throw', (tester) async {
      final seen = await pathSeenFor(
        tester,
        AppRoutes.filesPath('/holiday 100%.qdoc'),
      );
      expect(seen, '/holiday 100%.qdoc');
    });

    testWidgets('a literal %20 in a name is preserved', (tester) async {
      final seen = await pathSeenFor(
        tester,
        AppRoutes.filesPath('/odd%20name.qdoc'),
      );
      expect(seen, '/odd%20name.qdoc');
    });
  });

  group('/trash/:path addresses a folder in the trash', () {
    test('the root is /trash', () {
      expect(AppRoutes.trashFolder(null), '/trash');
      expect(AppRoutes.parseTrashFolder('', ''), isNull);
    });

    test('builds an encoded URL with the serial as a query param', () {
      expect(
        AppRoutes.trashFolder((
          serial: 'USB 1',
          trashName: '20260901T000000Z_ab_my album',
          path: '2024/day one',
        )),
        '/trash/20260901T000000Z_ab_my%20album/2024/day%20one?serial=USB+1',
      );
      expect(
        AppRoutes.trashFolder((serial: '', trashName: 'x_album', path: '')),
        '/trash/x_album',
      );
    });

    testWidgets('a built URL routes back to the same location', (tester) async {
      const location = (
        serial: 'USB1',
        trashName: 'x_holiday 100%',
        path: 'odd%20name/sub',
      );
      TrashLocation? seen;
      final router = GoRouter(
        initialLocation: AppRoutes.trash,
        routes: [
          GoRoute(
            path: AppRoutes.trash,
            builder: (_, _) => const Scaffold(body: Text('root')),
            routes: [
              GoRoute(
                path: ':path(.*)',
                builder: (_, state) {
                  // Mirrors the real builder.
                  seen = AppRoutes.parseTrashFolder(
                    state.pathParameters['path'] ?? '',
                    state.uri.queryParameters['serial'] ?? '',
                  );
                  return const Scaffold(body: Text('folder'));
                },
              ),
            ],
          ),
        ],
      );
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      router.go(AppRoutes.trashFolder(location));
      await tester.pumpAndSettle();

      expect(seen, location);
    });
  });

  group('AppRoutes.photosAlbum', () {
    test('names the album in the query, and is /photos for All photos', () {
      expect(AppRoutes.photosAlbum('3'), '/photos?album=3');
      expect(AppRoutes.photosAlbum('-2'), '/photos?album=-2');
      expect(AppRoutes.photosAlbum('Trips'), '/photos?album=Trips');
      expect(AppRoutes.photosAlbum(null), AppRoutes.photos);
      expect(AppRoutes.photosAlbum(''), AppRoutes.photos);
    });

    test('keeps slashes readable and encodes everything else', () {
      expect(
        AppRoutes.photosAlbum('Summer Trip/Japan'),
        '/photos?album=Summer%20Trip/Japan',
      );
      for (final name in ['A & B', 'C+D', '100%', 'x=1#y', 'Trips/Å']) {
        expect(
          Uri.parse(AppRoutes.photosAlbum(name)).queryParameters['album'],
          name,
          reason: name,
        );
      }
    });
  });

  // #1623: the terms gate only re-ran when `refreshListenable` fired, and
  // `activeHost` wasn't in that list. Connecting to a Quark for the first time
  // therefore left the user on the file browser until some later navigation
  // happened to re-run the redirect.
  group('the terms gate reacts to connecting a host', () {
    final settings = AppSettings.instance;

    setUpAll(() {
      // The session token lives in secure storage on native platforms, and
      // there's no plugin behind it in a unit test.
      mockSecureStorage();
    });

    Future<void> reset() async {
      while (settings.hosts.isNotEmpty) {
        await settings.removeHost(settings.hosts.length - 1);
      }
      await settings.setSessionToken(null);
    }

    setUp(reset);
    tearDown(reset);

    /// The real redirect and the real refresh listenable, over stub pages so
    /// the test doesn't mount the whole app.
    Future<GoRouter> pumpGatedRouter(WidgetTester tester) async {
      final router = GoRouter(
        initialLocation: AppRoutes.files,
        redirect: authRedirect,
        refreshListenable: routerRefreshListenable,
        routes: [
          GoRoute(
            path: AppRoutes.files,
            builder: (_, _) => const Scaffold(body: Text('files')),
          ),
          GoRoute(
            path: AppRoutes.settings,
            builder: (_, _) => const Scaffold(body: Text('settings')),
          ),
          GoRoute(
            path: AppRoutes.login,
            builder: (_, _) => const Scaffold(body: Text('login')),
          ),
          GoRoute(
            path: AppRoutes.terms,
            builder: (_, _) => const Scaffold(body: Text('terms')),
          ),
        ],
      );
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      return router;
    }

    // #1639: with no Quark configured, every route redirects to login.
    testWidgets('no host configured sends the user to login', (tester) async {
      await pumpGatedRouter(tester);

      expect(find.text('login'), findsOneWidget);
      expect(find.text('files'), findsNothing);
    });

    testWidgets('a deep link with no host configured still lands on login', (
      tester,
    ) async {
      final router = await pumpGatedRouter(tester);

      router.go(AppRoutes.settings);
      await tester.pumpAndSettle();

      expect(find.text('login'), findsOneWidget);
      expect(find.text('settings'), findsNothing);
    });

    // Connecting a Quark must show terms straight away even though the user is
    // sitting on a public route (#1631) — the terms gate runs ahead of the
    // public-route allowance for exactly this.
    testWidgets('adding the first host shows terms without any navigation', (
      tester,
    ) async {
      await pumpGatedRouter(tester);
      expect(find.text('login'), findsOneWidget);

      await settings.addHost(
        HostEntry(name: 'My Quark', hostAddress: 'http://quark.local'),
      );
      await tester.pumpAndSettle();

      expect(find.text('terms'), findsOneWidget);
      expect(find.text('login'), findsNothing);
    });

    // The reported repro: terms already accepted for the Quark you're on,
    // then you retype the backend URL in Settings. That points the app at a
    // Quark you've never accepted terms for, so the gate must fire again.
    testWidgets('retyping the backend URL sends an accepted user to terms', (
      tester,
    ) async {
      await settings.addHost(
        HostEntry(name: 'Mine', hostAddress: 'http://accepted.local'),
      );
      await settings.acceptTerms();
      // Signed in, because that is who is sitting in Settings retyping the
      // address. A signed-out user is sent to login instead (#1624).
      await settings.setSessionToken('test-session');

      final router = await pumpGatedRouter(tester);
      router.go(AppRoutes.settings);
      await tester.pumpAndSettle();
      expect(find.text('settings'), findsOneWidget);

      await settings.updateHost(
        0,
        HostEntry(name: 'Mine', hostAddress: 'http://never-seen.local'),
      );
      await tester.pumpAndSettle();

      expect(find.text('terms'), findsOneWidget);
    });

    testWidgets('switching to another host re-runs the gate', (tester) async {
      await settings.addHost(
        HostEntry(name: 'One', hostAddress: 'http://one.local'),
      );
      await settings.addHost(
        HostEntry(name: 'Two', hostAddress: 'http://two.local'),
      );

      final router = await pumpGatedRouter(tester);
      expect(find.text('terms'), findsOneWidget);

      // Force the browser back up, then switch hosts: the gate must catch it.
      router.go(AppRoutes.files);
      await tester.pumpAndSettle();

      await settings.setActiveIndex(0);
      await tester.pumpAndSettle();

      expect(find.text('terms'), findsOneWidget);
    });
  });

  // #2063: browser Back did nothing on Forgot password, and /forgot-password
  // typed as a URL was Page not found.
  group('browser history', () {
    final settings = AppSettings.instance;

    /// The browser's history stack, built from what the router reports to
    /// the engine: on web each report is a pushState, or a replaceState when
    /// it says `replace`.
    final history = <String>[];

    setUpAll(mockSecureStorage);

    Future<void> reset() async {
      while (settings.hosts.isNotEmpty) {
        await settings.removeHost(settings.hosts.length - 1);
      }
      await settings.setSessionToken(null);
      authStatusProbe = AuthService.checkStatus;
    }

    setUp(() async {
      await reset();
      history.clear();
      await settings.addHost(
        HostEntry(name: 'Home', hostAddress: 'http://history.local'),
      );
      await settings.acceptTerms();
      authStatusProbe = () async => const AuthStatus(setupComplete: true);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.navigation, (call) async {
            if (call.method != 'routeInformationUpdated') return null;
            final args = call.arguments as Map;
            final uri = (args['uri'] ?? args['location']).toString();
            if (args['replace'] == true && history.isNotEmpty) {
              history.last = uri;
            } else {
              history.add(uri);
            }
            return null;
          });
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.navigation, null);
      await reset();
    });

    /// Browser Back: the browser drops its current entry and the engine
    /// hands the framework the one before it.
    Future<void> browserBack(WidgetTester tester) async {
      history.removeLast();
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/navigation',
        const JSONMethodCodec().encodeMethodCall(
          MethodCall('pushRouteInformation', {
            'location': history.last,
            'state': null,
          }),
        ),
        (_) {},
      );
      await tester.pumpAndSettle();
    }

    /// The app's real routes and gate.
    Future<GoRouter> pumpRealRoutes(
      WidgetTester tester,
      String initialLocation,
    ) async {
      final testRouter = GoRouter(
        initialLocation: initialLocation,
        redirect: authRedirect,
        refreshListenable: routerRefreshListenable,
        routes: router.configuration.routes,
      );
      addTearDown(testRouter.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: testRouter));
      await tester.pumpAndSettle();
      return testRouter;
    }

    String location(GoRouter r) =>
        r.routeInformationProvider.value.uri.toString();

    testWidgets('/forgot-password opens recovery with the username kept', (
      tester,
    ) async {
      final r = await pumpRealRoutes(tester, '/forgot-password?username=ada');

      expect(find.byType(RecoverPage), findsOneWidget);
      expect(location(r), '/recover?username=ada');
      expect(find.text('ada'), findsOneWidget);
    });

    testWidgets('Forgot password is a history entry browser Back leaves', (
      tester,
    ) async {
      setViewport(tester, const Size(1200, 2400));

      final r = GoRouter(
        initialLocation: AppRoutes.login,
        redirect: authRedirect,
        refreshListenable: routerRefreshListenable,
        routes: [
          GoRoute(
            path: AppRoutes.login,
            builder: (context, _) => LoginPage(
              onLoginSuccess: () {},
              checkStatus: () => authStatusProbe(),
            ),
          ),
          GoRoute(
            path: AppRoutes.recover,
            builder: (_, state) => RecoverPage(
              initialUsername: state.uri.queryParameters['username'],
            ),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, 'ada');
      await tester.tap(find.text('Forgot password?'));
      await tester.pumpAndSettle();

      expect(find.byType(RecoverPage), findsOneWidget);
      expect(location(r), '/recover?username=ada');
      expect(history.last, '/recover?username=ada');

      await browserBack(tester);

      expect(find.byType(RecoverPage), findsNothing);
      expect(find.byType(LoginPage), findsOneWidget);
      expect(location(r), AppRoutes.login);
    });

    testWidgets('the recover page offers its own way back to sign in', (
      tester,
    ) async {
      final r = await pumpRealRoutes(tester, AppRoutes.recover);

      final back = find.byKey(const ValueKey('recover_back'));
      await tester.ensureVisible(back);
      await tester.tap(back);
      await tester.pumpAndSettle();

      expect(location(r), AppRoutes.login);
    });

    testWidgets('browser Back from Settings returns to Files', (tester) async {
      await settings.setSessionToken('a-token');
      final r = GoRouter(
        initialLocation: AppRoutes.files,
        redirect: authRedirect,
        refreshListenable: routerRefreshListenable,
        routes: [
          GoRoute(
            path: AppRoutes.files,
            builder: (_, _) => const Scaffold(body: Text('files')),
          ),
          GoRoute(
            path: AppRoutes.settings,
            builder: (_, _) => const Scaffold(body: Text('settings')),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();

      r.go(AppRoutes.settings);
      await tester.pumpAndSettle();
      expect(history, [AppRoutes.files, AppRoutes.settings]);

      await browserBack(tester);

      expect(find.text('files'), findsOneWidget);
      expect(location(r), AppRoutes.files);
    });

    // #2350: a tab switch is a history entry, so Back returns to the tab.
    testWidgets('browser Back from a Settings tab returns to the last tab', (
      tester,
    ) async {
      final r = GoRouter(
        initialLocation: AppRoutes.settings,
        routes: tabbedRoutes(
          path: AppRoutes.settings,
          tabs: SettingsTab.values,
          builder: (tab, onTabSelected) => Scaffold(
            body: TextButton(
              onPressed: () => onTabSelected(SettingsTab.account),
              child: Text('settings ${tab.slug}'),
            ),
          ),
        ),
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();

      await tester.tap(find.text('settings appearance'));
      await tester.pumpAndSettle();
      expect(location(r), AppRoutes.settingsTab(SettingsTab.account));

      await browserBack(tester);

      expect(find.text('settings appearance'), findsOneWidget);
      expect(location(r), AppRoutes.settingsTab(SettingsTab.appearance));
    });
  });

  // #5166, #5170, #5470: Quark admin's tabs are sections of Settings, and
  // General is split into Appearance, This device, Notifications, and Apps.
  group('the Settings sections', () {
    test('declare the expected slugs', () {
      expect(SettingsTab.values.map(AppRoutes.settingsTab), [
        '/settings/appearance',
        '/settings/device',
        '/settings/notifications',
        '/settings/apps',
        '/settings/account',
        '/settings/people',
        '/settings/storage',
        '/settings/health',
        '/settings/jobs',
        '/settings/network',
        '/settings/maintenance',
        '/settings/about',
      ]);
    });

    test('that look after the whole Quark are admin-only, but Jobs', () {
      expect(adminRoutes, {
        '/settings/health',
        '/settings/people',
        '/settings/storage',
        '/settings/network',
        '/settings/maintenance',
      });
    });

    test('declares Settings > Maintenance > Updates under adminRoutes', () {
      final paths = router.configuration.routes
          .whereType<GoRoute>()
          .map((route) => route.path)
          .toList();
      expect(paths, contains(AppRoutes.settingsUpdates));
      expect(
        adminRoutes.any(
          (admin) =>
              AppRoutes.settingsUpdates == admin ||
              AppRoutes.settingsUpdates.startsWith('$admin/'),
        ),
        isTrue,
      );
    });

    test('the app declares the old paths before the Settings sections', () {
      final paths = router.configuration.routes
          .whereType<GoRoute>()
          .map((route) => route.path)
          .toList();
      for (final alias in adminAliases) {
        expect(
          paths.indexOf(alias.path),
          lessThan(paths.indexOf('/settings/:tab')),
          reason: alias.path,
        );
      }
    });

    Future<GoRouter> pumpApp(WidgetTester tester, String location) async {
      Widget page(String name) => Text(name, textDirection: TextDirection.ltr);
      final r = GoRouter(
        initialLocation: location,
        // One redirect and no more: an old link that took two hops, through
        // another old path, would hit the limit and fail.
        redirectLimit: 1,
        routes: [
          ...adminAliases,
          GoRoute(
            path: AppRoutes.settings,
            builder: (_, _) => page('settings list'),
          ),
          GoRoute(
            path: '${AppRoutes.settings}/:tab',
            builder: (_, state) =>
                page('settings ${state.pathParameters['tab']}'),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();
      return r;
    }

    const quarkTabs = [
      'health',
      'people',
      'storage',
      'network',
      'maintenance',
      'jobs',
    ];

    for (final (old, now) in [
      ('/users', '/settings/people'),
      ('/users/accounts', '/settings/people'),
      ('/users/groups?x=1', '/settings/people?x=1'),
      ('/settings/updates', '/settings/maintenance'),
      ('/settings/features?x=1', '/settings/maintenance?x=1'),
      ('/health', '/settings/health'),
      ('/devices', '/settings/storage'),
      ('/jobs', '/settings/jobs'),
      for (final page in ['/admin', '/system']) ...[
        (page, '/settings/health'),
        ('$page?x=1', '/settings/health?x=1'),
        for (final tab in quarkTabs) ('$page/$tab', '/settings/$tab'),
        ('$page/people?x=1', '/settings/people?x=1'),
        // A tab that is gone opens where the old page did.
        ('$page/gone', '/settings/health'),
      ],
    ]) {
      testWidgets('$old lands on $now', (tester) async {
        final r = await pumpApp(tester, old);

        expect(r.routerDelegate.currentConfiguration.uri.toString(), now);
        expect(
          find.text('settings ${Uri.parse(now).pathSegments.last}'),
          findsOneWidget,
        );
      });
    }

    for (final tab in SettingsTab.values) {
      testWidgets('/settings/${tab.slug} opens in Settings', (tester) async {
        await pumpApp(tester, AppRoutes.settingsTab(tab));

        expect(find.text('settings ${tab.slug}'), findsOneWidget);
      });
    }

    testWidgets('the bare path stays put, for the list', (tester) async {
      final r = await pumpApp(tester, AppRoutes.settings);

      expect(r.routerDelegate.currentConfiguration.uri.toString(), '/settings');
      expect(find.text('settings list'), findsOneWidget);
    });
  });

  // #2349: a page whose tabs have their own URLs.
  group('tabbedRoutes', () {
    Future<GoRouter> pumpTabbed(
      WidgetTester tester,
      String location, {
      SettingsTab Function(BuildContext context)? initialTab,
    }) async {
      final r = GoRouter(
        initialLocation: location,
        routes: tabbedRoutes(
          path: AppRoutes.settings,
          tabs: SettingsTab.values,
          initialTab: initialTab,
          builder: (tab, onTabSelected) =>
              _TabbedPage(tab: tab, onTabSelected: onTabSelected),
        ),
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();
      return r;
    }

    String at(GoRouter r) =>
        r.routerDelegate.currentConfiguration.uri.toString();

    setUp(() => _TabbedPageState.created = 0);

    testWidgets('the base path redirects to the first tab', (tester) async {
      final r = await pumpTabbed(tester, AppRoutes.settings);

      expect(at(r), '/settings/appearance');
      expect(find.text('tab appearance'), findsOneWidget);
    });

    testWidgets('a tab URL opens on that tab', (tester) async {
      final r = await pumpTabbed(tester, '/settings/account');

      expect(at(r), '/settings/account');
      expect(find.text('tab account'), findsOneWidget);
    });

    testWidgets('an unknown tab redirects to the first tab', (tester) async {
      final r = await pumpTabbed(tester, '/settings/bogus');

      expect(at(r), '/settings/appearance');
      expect(find.text('tab appearance'), findsOneWidget);
    });

    testWidgets('the query string survives the redirect', (tester) async {
      final base = await pumpTabbed(tester, '/settings?serial=abc');
      expect(at(base), '/settings/appearance?serial=abc');

      base.go('/settings/bogus?serial=abc');
      await tester.pumpAndSettle();
      expect(at(base), '/settings/appearance?serial=abc');
    });

    testWidgets('switching tabs keeps the same page State', (tester) async {
      final r = await pumpTabbed(tester, AppRoutes.settings);
      final before = tester.state(find.byType(_TabbedPage));

      await tester.tap(find.byKey(const ValueKey('select_account')));
      await tester.pumpAndSettle();

      expect(at(r), '/settings/account');
      expect(find.text('tab account'), findsOneWidget);
      expect(tester.state(find.byType(_TabbedPage)), same(before));

      // The browser's back button lands as a go to the earlier URL.
      r.go('/settings/appearance');
      await tester.pumpAndSettle();

      expect(find.text('tab appearance'), findsOneWidget);
      expect(tester.state(find.byType(_TabbedPage)), same(before));
      expect(_TabbedPageState.created, 1);
    });

    // #2521: a page whose opening tab is a setting.
    testWidgets('initialTab is where the base path and an unknown tab land', (
      tester,
    ) async {
      var initial = SettingsTab.account;
      final r = await pumpTabbed(
        tester,
        '/settings?serial=abc',
        initialTab: (_) => initial,
      );
      expect(at(r), '/settings/account?serial=abc');
      expect(find.text('tab account'), findsOneWidget);

      r.go('/settings/bogus?serial=abc');
      await tester.pumpAndSettle();
      expect(at(r), '/settings/account?serial=abc');

      // Read on every redirect, so a changed setting needs no restart.
      initial = SettingsTab.appearance;
      r.go(AppRoutes.settings);
      await tester.pumpAndSettle();
      expect(at(r), '/settings/appearance');
    });

    testWidgets('a tab URL wins over initialTab', (tester) async {
      final r = await pumpTabbed(
        tester,
        '/settings/appearance',
        initialTab: (_) => SettingsTab.account,
      );

      expect(at(r), '/settings/appearance');
      expect(find.text('tab appearance'), findsOneWidget);
    });

    testWidgets('the app opens /calendar on the view chosen in Settings', (
      tester,
    ) async {
      final chosen = AppSettings.instance.defaultCalendarView;
      chosen.value = CalendarView.week;
      addTearDown(() => chosen.value = null);
      final r = GoRouter(
        initialLocation: AppRoutes.calendar,
        routes: [
          // The app's own redirect, under a stand-in for the page.
          ...router.configuration.routes.whereType<GoRoute>().where(
            (route) => route.path == AppRoutes.calendar,
          ),
          GoRoute(
            path: '${AppRoutes.calendar}/:view',
            builder: (_, state) =>
                Text('calendar ${state.pathParameters['view']}'),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();
      expect(at(r), '/calendar/week');

      chosen.value = CalendarView.month;
      r.go('${AppRoutes.calendar}?date=2026-09-29');
      await tester.pumpAndSettle();
      expect(at(r), '/calendar/month?date=2026-09-29');
      expect(find.text('calendar month'), findsOneWidget);

      // Search query parameter survives the bare /calendar redirect (#4825).
      r.go('${AppRoutes.calendar}?q=boiler');
      await tester.pumpAndSettle();
      expect(at(r), '/calendar/month?q=boiler');
      expect(
        AppRoutes.calendarView(
          CalendarView.week,
          date: DateTime(2026, 9, 29),
          query: 'boiler',
        ),
        '/calendar/week?date=2026-09-29&q=boiler',
      );
      expect(
        AppRoutes.calendarView(
          CalendarView.week,
          date: DateTime(2026, 9, 29),
          query: '',
        ),
        '/calendar/week?date=2026-09-29',
      );
    });

    // #4231: with no view chosen, a phone opens on List and a wider screen
    // on Week.
    for (final (name, size, view) in [
      ('narrow', const Size(360, 640), 'list'),
      ('wide', const Size(1280, 800), 'week'),
    ]) {
      testWidgets('$name: with nothing chosen /calendar opens on $view', (
        tester,
      ) async {
        setViewport(tester, size);
        AppSettings.instance.defaultCalendarView.value = null;
        final r = GoRouter(
          initialLocation: AppRoutes.calendar,
          routes: [
            ...router.configuration.routes.whereType<GoRoute>().where(
              (route) => route.path == AppRoutes.calendar,
            ),
            GoRoute(
              path: '${AppRoutes.calendar}/:view',
              builder: (_, state) =>
                  Text('calendar ${state.pathParameters['view']}'),
            ),
          ],
        );
        addTearDown(r.dispose);
        await tester.pumpWidget(MaterialApp.router(routerConfig: r));
        await tester.pumpAndSettle();
        expect(at(r), '/calendar/$view');
      });
    }
  });

  // #2351: Health, Devices and Jobs became tabs of the System page, then
  // Quark admin (#4213), and are sections of Settings now (#5166).
  group('the pages Settings took in', () {
    Future<GoRouter> pumpLegacy(WidgetTester tester, String location) async {
      const legacy = {
        AppRoutes.admin,
        AppRoutes.health,
        AppRoutes.devices,
        AppRoutes.jobs,
      };
      final r = GoRouter(
        initialLocation: location,
        routes: [
          // The app's own redirects, under a stand-in for the page.
          ...router.configuration.routes.whereType<GoRoute>().where(
            (route) => legacy.contains(route.path),
          ),
          GoRoute(
            path: '${AppRoutes.settings}/:tab',
            builder: (_, state) => Text('admin ${state.pathParameters['tab']}'),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();
      return r;
    }

    String at(GoRouter r) =>
        r.routerDelegate.currentConfiguration.uri.toString();

    testWidgets('/admin opens Health', (tester) async {
      final r = await pumpLegacy(tester, AppRoutes.admin);

      expect(at(r), '/settings/health');
      expect(find.text('admin health'), findsOneWidget);
    });

    for (final (old, tab) in [
      ('/health', SettingsTab.health),
      ('/devices', SettingsTab.storage),
      ('/jobs', SettingsTab.jobs),
    ]) {
      testWidgets('$old redirects to its tab with the query kept', (
        tester,
      ) async {
        final r = await pumpLegacy(tester, '$old?serial=abc');

        expect(at(r), '${AppRoutes.settingsTab(tab)}?serial=abc');
        expect(find.text('admin ${tab.slug}'), findsOneWidget);
      });
    }
  });

  // #3283, #2995: Music's tabs each have a URL, and detail pages deep-link.
  group('music routes', () {
    const details = [
      '/music/albums/:albumKey',
      '/music/artists/:name',
      '/music/playlists/:name',
      '/music/composers/:name',
      '/music/works/:workKey',
    ];

    test('the app declares the tabs and detail pages', () {
      final paths = router.configuration.routes.whereType<GoRoute>().map(
        (route) => route.path,
      );
      expect(paths, containsAll([AppRoutes.music, '/music/:tab', ...details]));
      expect(MusicTab.values.map(AppRoutes.musicTab), [
        '/music/songs',
        '/music/albums',
        '/music/artists',
        '/music/genres',
        '/music/playlists',
        '/music/composers',
        '/music/works',
      ]);
      expect(
        AppRoutes.musicPlaylist('Road Trip'),
        '/music/playlists/Road%20Trip',
      );
      expect(
        AppRoutes.musicComposer('Ludwig van Beethoven'),
        '/music/composers/Ludwig%20van%20Beethoven',
      );
      expect(AppRoutes.musicWork('mb:1234'), '/music/works/mb%3A1234');
    });

    /// The app's music route paths, each building a stand-in naming its
    /// parameters.
    Future<GoRouter> pumpMusic(WidgetTester tester, String location) async {
      final r = GoRouter(
        initialLocation: location,
        routes: [
          for (final path in details)
            GoRoute(
              path: path,
              builder: (_, state) => Text(
                'detail ${state.pathParameters.values.single}',
                textDirection: TextDirection.ltr,
              ),
            ),
          ...tabbedRoutes(
            path: AppRoutes.music,
            tabs: MusicTab.values,
            builder: (tab, _) =>
                Text('music ${tab.slug}', textDirection: TextDirection.ltr),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();
      return r;
    }

    String at(GoRouter r) =>
        r.routerDelegate.currentConfiguration.uri.toString();

    testWidgets('/music opens Songs', (tester) async {
      final r = await pumpMusic(tester, AppRoutes.music);
      expect(at(r), '/music/songs');
      expect(find.text('music songs'), findsOneWidget);
    });

    testWidgets('/music/albums is the tab, not an album', (tester) async {
      await pumpMusic(tester, AppRoutes.musicTab(MusicTab.albums));
      expect(find.text('music albums'), findsOneWidget);
    });

    testWidgets('an album link opens the album', (tester) async {
      final r = await pumpMusic(tester, AppRoutes.musicAlbum('3f2a'));
      expect(at(r), '/music/albums/3f2a');
      expect(find.text('detail 3f2a'), findsOneWidget);
    });

    testWidgets('an artist name arrives decoded, slash and all', (
      tester,
    ) async {
      final r = await pumpMusic(tester, AppRoutes.musicArtist('AC/DC & Co'));
      expect(at(r), '/music/artists/AC%2FDC%20%26%20Co');
      expect(find.text('detail AC/DC & Co'), findsOneWidget);
    });
  });

  // #4895: Books has a Library and a Collections tab, and each collection a
  // page of its own under the Collections tab's URL.
  group('Books tabs', () {
    test('the app mounts the tabs and the collection page', () {
      final paths = router.configuration.routes.whereType<GoRoute>().map(
        (route) => route.path,
      );
      expect(
        paths,
        containsAll([
          AppRoutes.books,
          '/books/:tab',
          '/books/collections/:id',
          '/books/authors/:name',
          '/books/series/:name',
        ]),
      );
      expect(AppRoutes.booksTab(BooksTab.collections), '/books/collections');
      expect(AppRoutes.booksTab(BooksTab.insights), '/books/insights');
      expect(AppRoutes.bookCollection(3), '/books/collections/3');
    });

    // #4893, #4918, #5454: Authors and Series come after the Library, then
    // Collections, Notes and Insights.
    test('are Library, Authors, Series, Collections, Notes and Insights', () {
      expect(BooksTab.values.map(AppRoutes.booksTab), [
        '/books/library',
        '/books/authors',
        '/books/series',
        '/books/collections',
        '/books/notes',
        '/books/insights',
      ]);
    });

    // #5454: the Notes tab opens a book with its notebook showing.
    test('a book and a PDF can be opened at their notebook', () {
      expect(
        AppRoutes.bookReaderPath(
          'books/a novel.epub',
          serial: 'STICK',
          from: '/books/notes',
          notebook: true,
        ),
        '/read/books/a%20novel.epub?serial=STICK&notebook=1&from=/books/notes',
      );
      expect(
        AppRoutes.viewFilePath('papers/manual.pdf', notebook: true),
        '/view/papers/manual.pdf?notebook=1',
      );
      expect(AppRoutes.bookReaderPath('a.epub'), '/read/a.epub');
    });

    test('an author and a series have links of their own', () {
      expect(
        AppRoutes.bookAuthor('Jane Austen'),
        '/books/authors/Jane%20Austen',
      );
      expect(AppRoutes.bookAuthor(''), '/books/authors/-');
      expect(
        AppRoutes.bookSeries('Tom & Jerry'),
        '/books/series/Tom%20%26%20Jerry',
      );
    });

    Future<GoRouter> pumpBooks(WidgetTester tester, String location) async {
      final r = GoRouter(
        initialLocation: location,
        routes: [
          ...tabbedRoutes(
            path: AppRoutes.books,
            tabs: BooksTab.values,
            builder: (tab, _) =>
                Text('books ${tab.slug}', textDirection: TextDirection.ltr),
          ),
          GoRoute(
            path: '/books/collections/:id',
            builder: (_, state) => Text(
              'collection ${state.pathParameters['id']}',
              textDirection: TextDirection.ltr,
            ),
          ),
          GoRoute(
            path: '/books/series/:name',
            builder: (_, state) => Text(
              'series ${state.pathParameters['name']}',
              textDirection: TextDirection.ltr,
            ),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();
      return r;
    }

    testWidgets('/books opens the Library', (tester) async {
      final r = await pumpBooks(tester, AppRoutes.books);
      expect(
        r.routerDelegate.currentConfiguration.uri.toString(),
        '/books/library',
      );
      expect(find.text('books library'), findsOneWidget);
    });

    testWidgets('the bare path keeps its query', (tester) async {
      final r = await pumpBooks(tester, '${AppRoutes.books}?q=dune');
      expect(
        r.routerDelegate.currentConfiguration.uri.toString(),
        '/books/library?q=dune',
      );
    });

    testWidgets('an unknown tab opens the Library with the query kept', (
      tester,
    ) async {
      final r = await pumpBooks(tester, '/books/shelves?q=dune');
      expect(
        r.routerDelegate.currentConfiguration.uri.toString(),
        '/books/library?q=dune',
      );
      expect(find.text('books library'), findsOneWidget);
    });

    testWidgets('the Authors and Series tabs open', (tester) async {
      await pumpBooks(tester, AppRoutes.booksTab(BooksTab.authors));
      expect(find.text('books authors'), findsOneWidget);
      await pumpBooks(tester, AppRoutes.booksTab(BooksTab.series));
      expect(find.text('books series'), findsOneWidget);
    });

    testWidgets('a series link opens the series by its name', (tester) async {
      await pumpBooks(tester, AppRoutes.bookSeries('Tom & Jerry'));
      expect(find.text('series Tom & Jerry'), findsOneWidget);
    });

    testWidgets('a collection link opens the collection', (tester) async {
      await pumpBooks(tester, AppRoutes.bookCollection(7));
      expect(find.text('collection 7'), findsOneWidget);
    });
  });

  // #2350: Settings' tabs each have a URL, and General comes first.
  group('Settings tabs', () {
    test('the app mounts every Settings tab under one route', () {
      final paths = router.configuration.routes.whereType<GoRoute>().map(
        (route) => route.path,
      );
      expect(paths, containsAll([AppRoutes.settings, '/settings/:tab']));
    });

    test('the app declares account and data before the Settings tabs', () {
      final paths = router.configuration.routes
          .whereType<GoRoute>()
          .map((route) => route.path)
          .toList();
      expect(
        paths.indexOf(AppRoutes.accountAndData),
        lessThan(paths.indexOf('/settings/:tab')),
      );
      expect(paths.indexOf(AppRoutes.accountAndData), isNot(-1));
    });

    // #4077: the API explorer is a sibling of the tabs, open to every
    // signed-in user.
    test('the app declares the API explorer before the Settings tabs', () {
      final paths = router.configuration.routes
          .whereType<GoRoute>()
          .map((route) => route.path)
          .toList();
      expect(paths.indexOf(AppRoutes.apiExplorer), isNot(-1));
      expect(
        paths.indexOf(AppRoutes.apiExplorer),
        lessThan(paths.indexOf('/settings/:tab')),
      );
      expect(
        adminRoutes.where(
          (admin) =>
              AppRoutes.apiExplorer == admin ||
              AppRoutes.apiExplorer.startsWith('$admin/'),
        ),
        isEmpty,
      );
    });

    /// The app's own section routes and redirects, under stand-ins for the
    /// page.
    Future<GoRouter> pumpSettings(WidgetTester tester, String location) async {
      final r = GoRouter(
        initialLocation: location,
        routes: [
          for (final route in settingsRoutes)
            if (route.path == AppRoutes.settings)
              GoRoute(
                path: route.path,
                builder: (_, _) => const Text(
                  'settings list',
                  textDirection: TextDirection.ltr,
                ),
              )
            else if (route.path == '${AppRoutes.settings}/:tab')
              GoRoute(
                path: route.path,
                redirect: route.redirect,
                builder: (_, state) => Text(
                  'settings ${state.pathParameters['tab']}',
                  textDirection: TextDirection.ltr,
                ),
              )
            else
              route,
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();
      return r;
    }

    String at(GoRouter r) =>
        r.routerDelegate.currentConfiguration.uri.toString();

    // #5166: the bare path is the list of sections, not a redirect.
    testWidgets('/settings stays on the list', (tester) async {
      final r = await pumpSettings(tester, AppRoutes.settings);

      expect(at(r), '/settings');
      expect(find.text('settings list'), findsOneWidget);
    });

    for (final tab in SettingsTab.values) {
      testWidgets('/settings/${tab.slug} opens that section', (tester) async {
        final r = await pumpSettings(tester, AppRoutes.settingsTab(tab));

        expect(at(r), '/settings/${tab.slug}');
        expect(find.text('settings ${tab.slug}'), findsOneWidget);
      });
    }

    testWidgets('an unknown section lands on the list with the query kept', (
      tester,
    ) async {
      final r = await pumpSettings(tester, '/settings/gone?x=1');

      expect(at(r), '/settings?x=1');
      expect(find.text('settings list'), findsOneWidget);
    });

    // #5170: General was split; /settings/general redirects to /settings/device
    // where backend hosts live, keeping any query parameters.
    testWidgets('/settings/general redirects to /settings/device', (
      tester,
    ) async {
      final r = await pumpSettings(tester, '/settings/general?x=1');

      expect(at(r), '/settings/device?x=1');
      expect(find.text('settings device'), findsOneWidget);
    });
  });

  // #2421: chat lives at /chat/:channelId, and an admin can switch it off.
  group('chat routes', () {
    final settings = AppSettings.instance;

    Future<void> reset() async {
      while (settings.hosts.isNotEmpty) {
        await settings.removeHost(settings.hosts.length - 1);
      }
      await settings.setSessionToken(null);
      authStatusProbe = AuthService.checkStatus;
      settings.featureFlags.value = const [];
    }

    setUpAll(mockSecureStorage);

    tearDown(reset);

    String at(GoRouter r) =>
        r.routerDelegate.currentConfiguration.uri.toString();

    /// The app's /chat redirect and gate, with a stand-in for the page, in a
    /// wide window unless [size] says otherwise.
    Future<GoRouter> pumpGated(
      WidgetTester tester,
      String location, {
      Size size = const Size(1280, 800),
    }) async {
      setViewport(tester, size);
      final chat = router.configuration.routes.whereType<GoRoute>().firstWhere(
        (route) => route.path == AppRoutes.chat,
      );
      final r = GoRouter(
        initialLocation: location,
        redirect: authRedirect,
        refreshListenable: routerRefreshListenable,
        routes: [
          ...adminAliases,
          GoRoute(
            path: '${AppRoutes.settings}/:tab',
            builder: (_, state) =>
                Text('settings ${state.pathParameters['tab']}'),
          ),
          GoRoute(
            path: AppRoutes.chat,
            redirect: chat.redirect,
            builder: (_, _) => const Text('chat list'),
          ),
          GoRoute(
            path: '${AppRoutes.chat}/:channelId',
            builder: (_, state) =>
                Text('chat ${state.pathParameters['channelId']}'),
          ),
          GoRoute(
            path: '${AppRoutes.calendar}/:view',
            builder: (_, state) =>
                Text('calendar ${state.pathParameters['view']}'),
          ),
          GoRoute(
            path: AppRoutes.slides,
            builder: (_, _) => const Text('slides'),
          ),
          GoRoute(
            path: '${AppRoutes.slides}/:path(.*)',
            builder: (_, state) =>
                Text('slides ${state.pathParameters['path']}'),
          ),
          GoRoute(
            path: AppRoutes.displaySignIn,
            builder: (_, _) => const Text('display sign-in'),
          ),
          GoRoute(
            path: AppRoutes.addQuark,
            builder: (_, _) => const Text('connect'),
          ),
          GoRoute(
            path: AppRoutes.invite,
            builder: (_, _) => const Text('invite'),
          ),
          GoRoute(
            path: AppRoutes.files,
            // A Scaffold like the real page: refusing an admin-only page
            // explains itself in a snack bar over Files (#2477).
            builder: (_, _) => const Scaffold(body: Text('files')),
          ),
          GoRoute(
            path: AppRoutes.login,
            builder: (_, _) => const Text('login'),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();
      return r;
    }

    Future<void> signIn() async {
      await reset();
      await settings.addHost(
        HostEntry(name: 'Home', hostAddress: 'http://chat.local'),
      );
      await settings.acceptTerms();
      await settings.setSessionToken('token');
      authStatusProbe = () async => const AuthStatus(setupComplete: true);
      settings.featureFlags.value = const [];
    }

    test('the app declares /chat and one route for every channel', () {
      final paths = router.configuration.routes.whereType<GoRoute>().map(
        (r) => r.path,
      );
      expect(paths, containsAll([AppRoutes.chat, '/chat/:channelId']));
      expect(AppRoutes.chatChannel('12'), '/chat/12');
      // #4348: the open side conversation rides in the query.
      expect(AppRoutes.chatChannel('12', branch: '40'), '/chat/12?branch=40');
    });

    testWidgets('/chat opens general on a wide window', (tester) async {
      await signIn();
      final r = await pumpGated(tester, AppRoutes.chat);

      expect(at(r), '/chat/general');
      expect(find.text('chat general'), findsOneWidget);
    });

    // #4232: a phone opens on the channel list instead.
    testWidgets('/chat stays the channel list on a narrow window', (
      tester,
    ) async {
      await signIn();
      final r = await pumpGated(
        tester,
        AppRoutes.chat,
        size: const Size(360, 640),
      );

      expect(at(r), AppRoutes.chat);
      expect(find.text('chat list'), findsOneWidget);
    });

    testWidgets('a channel link is kept when chat is on', (tester) async {
      await signIn();
      final r = await pumpGated(tester, '/chat/12');

      expect(at(r), '/chat/12');
    });

    testWidgets('a side conversation link is kept through /chat (#4348)', (
      tester,
    ) async {
      await signIn();
      for (final (location, lands) in [
        ('/chat/12?branch=40', '/chat/12?branch=40'),
        ('/chat?branch=40', '/chat/general?branch=40'),
      ]) {
        final r = await pumpGated(tester, location);
        expect(at(r), lands, reason: location);
      }
    });

    // #2542, #4152: the beta features moved to Quark admin › Maintenance, an
    // admin's, and the old Features tab's URL follows them there.
    testWidgets('the old Features tab of Settings is for admins only', (
      tester,
    ) async {
      await signIn();
      var r = await pumpGated(tester, '/settings/features');
      expect(at(r), AppRoutes.files);

      authStatusProbe = () async =>
          const AuthStatus(setupComplete: true, isAdmin: true);
      r = await pumpGated(tester, '/settings/features');
      expect(at(r), '/settings/maintenance');
    });

    // #2500: signing in from a chat link returns to that link.
    testWidgets('a signed-out chat link comes back after signing in', (
      tester,
    ) async {
      await signIn();
      await settings.setSessionToken(null);
      final r = await pumpGated(tester, '/chat/12?x=1');
      expect(at(r), '/login?from=${Uri.encodeComponent('/chat/12?x=1')}');

      await settings.setSessionToken('token');
      await tester.pumpAndSettle();
      expect(at(r), '/chat/12?x=1');
    });

    // #3435: a phone that scans a screen's code while signed out signs in
    // first, then lands on the approval with the code still on it.
    testWidgets('a signed-out screen code comes back after signing in', (
      tester,
    ) async {
      await signIn();
      await settings.setSessionToken(null);
      const link = '${AppRoutes.displaySignIn}?displayCode=abc234';
      final r = await pumpGated(tester, link);
      expect(at(r), '/login?from=${Uri.encodeComponent(link)}');

      await settings.setSessionToken('token');
      await tester.pumpAndSettle();
      expect(at(r), link);
    });

    // #2345: a connect QR code opens on a phone with no Quark saved and no
    // session, since saving one and signing in is what it does, and its
    // one-time code is never copied into a `from` parameter.
    testWidgets('a connect code opens with no Quark and no session', (
      tester,
    ) async {
      const link = '${AppRoutes.addQuark}?v=1&h=quark.local&c=secret';
      final r = await pumpGated(tester, link);
      expect(at(r), link);
      expect(find.text('connect'), findsOneWidget);
    });

    testWidgets('an invitation link opens with no Quark and no session', (
      tester,
    ) async {
      const link = '${AppRoutes.invite}?v=1&h=quark.local&c=secret';
      final r = await pumpGated(tester, link);
      expect(at(r), link);
      expect(find.text('invite'), findsOneWidget);
    });

    testWidgets('a signed-out Files visit is remembered across sign-in', (
      tester,
    ) async {
      await signIn();
      await settings.setSessionToken(null);
      final r = await pumpGated(tester, AppRoutes.files);
      expect(at(r), '/login?from=${Uri.encodeComponent(AppRoutes.files)}');

      await settings.setSessionToken('token');
      await tester.pumpAndSettle();
      expect(at(r), AppRoutes.files);
    });

    test('signing in only returns somewhere inside the app', () {
      expect(destinationAfterSignIn('/chat/12'), '/chat/12');
      expect(destinationAfterSignIn('/files/a%20b?x=1'), '/files/a%20b?x=1');
      for (final from in [
        null,
        '',
        'chat/12',
        '//evil.example/chat',
        'https://evil.example/',
        'javascript:alert(1)',
        '/login',
        '/login?from=${Uri.encodeComponent('/chat/12')}',
      ]) {
        expect(destinationAfterSignIn(from), AppRoutes.files, reason: from);
      }
    });

    testWidgets('the login route sends a fresh sign-in back to its link', (
      tester,
    ) async {
      final login = router.configuration.routes.whereType<GoRoute>().firstWhere(
        (route) => route.path == AppRoutes.login,
      );
      final r = GoRouter(
        initialLocation: '/login?from=${Uri.encodeComponent('/chat/12')}',
        routes: [
          login,
          GoRoute(
            path: '${AppRoutes.chat}/:channelId',
            builder: (_, state) =>
                Text('chat ${state.pathParameters['channelId']}'),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pump();

      tester.widget<LoginPage>(find.byType(LoginPage)).onLoginSuccess();
      await tester.pumpAndSettle();
      expect(at(r), '/chat/12');
    });

    testWidgets('an unknown channel says so and keeps its URL (#2499)', (
      tester,
    ) async {
      final chat = FakeChat();
      final r = GoRouter(
        initialLocation: '/chat/999',
        routes: [
          GoRoute(
            path: '${AppRoutes.chat}/:channelId',
            builder: (_, state) => ChatPage(
              channelId: state.pathParameters['channelId']!,
              controller: chat.controller,
            ),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();

      expect(at(r), '/chat/999');
      expect(find.byKey(const ValueKey('chat_channel_not_found')), findsOne);

      await tester.tap(
        find.byKey(const ValueKey('chat_channel_not_found_open_general')),
      );
      await tester.pumpAndSettle();
      expect(at(r), '/chat/1');
      expect(find.text('# general'), findsOneWidget);
    });
  });

  // #2328: every kind with an in-app viewer opens at its own URL, so a reload
  // or a shared link reopens it, and browser back closes it.
  group('/view/:path', () {
    test('keeps a kind with a viewer on its own URL', () {
      for (final path in [
        'photos/beach.jpg',
        'art/logo.svg',
        'movies/clip.mp4',
        'music/song.mp3',
        'papers/report.pdf',
        'misc/blob.bin',
      ]) {
        expect(viewFileRedirect(path, null), isNull, reason: path);
      }
    });

    // #4842: Books, Files, search and a pasted link all reach the reader
    // through /view, and Books' `from` still closes the book back to Books.
    test('a /view link to an EPUB opens the book reader', () {
      expect(
        viewFileRedirect('books/novel.epub', null),
        '/read/books/novel.epub',
      );
      expect(
        viewFileRedirect('my books/novel.EPUB', 's1', from: AppRoutes.books),
        '/read/my%20books/novel.EPUB?serial=s1&from=/books',
      );
      expect(
        AppRoutes.bookReaderPath('a b/novel.epub', serial: 's1'),
        '/read/a%20b/novel.epub?serial=s1',
      );
      for (final ext in ['cbz', 'cbr', 'cb7', 'cbt']) {
        expect(
          viewFileRedirect('comics/issue1.$ext', null, from: AppRoutes.books),
          '/read/comics/issue1.$ext?from=/books',
        );
        expect(
          viewFileRedirect('comics/ISSUE1.${ext.toUpperCase()}', 's1'),
          '/read/comics/ISSUE1.${ext.toUpperCase()}?serial=s1',
        );
      }
    });

    test('a /view link to an M4B opens the audiobook player (#4932)', () {
      expect(
        viewFileRedirect('Audiobooks/Dune.m4b', null),
        '/listen/Audiobooks/Dune.m4b',
      );
      expect(
        viewFileRedirect('My Books/Dune.M4B', 's1', from: AppRoutes.books),
        '/listen/My%20Books/Dune.M4B?serial=s1&from=/books',
      );
      expect(
        AppRoutes.audiobookPath('Audiobooks/My Book', serial: 's1'),
        '/listen/Audiobooks/My%20Book?serial=s1',
      );
    });

    test('sends a kind with an editor to the editor, serial kept', () {
      expect(
        viewFileRedirect('a b/q1.qdoc', 's1'),
        '/docs/a%20b/q1.qdoc?serial=s1',
      );
      expect(viewFileRedirect('budget.qsheet', null), '/sheets/budget.qsheet');
      expect(
        viewFileRedirect('talks/q1.qslide', 's1'),
        '/slides/talks/q1.qslide?serial=s1',
      );
      expect(
        viewFileRedirect('notes/readme.txt', null),
        '/code/notes/readme.txt',
      );
    });

    test('a /view link to source or a log opens the code viewer', () {
      expect(viewFileRedirect('src/main.go', null), '/code/src/main.go');
      expect(
        viewFileRedirect('logs/server.log', 's1'),
        '/code/logs/server.log?serial=s1',
      );
    });

    test('a /view link to a document opens the document viewer', () {
      for (final name in ['cv.docx', 'cv.DOCM', 'cv.odt', 'cv.rtf']) {
        expect(
          viewFileRedirect('papers/$name', null),
          '/document/papers/$name',
          reason: name,
        );
      }
      expect(
        viewFileRedirect('my papers/cv.docx', 's1'),
        '/document/my%20papers/cv.docx?serial=s1',
      );
    });

    test(
      'a /view link to a PowerPoint or ODP opens the presentation viewer',
      () {
        for (final name in [
          'deck.pptx',
          'deck.PPTM',
          'show.ppsx',
          'deck.odp',
          'DECK.ODP',
        ]) {
          expect(
            viewFileRedirect('talks/$name', null),
            '/presentation/talks/$name',
            reason: name,
          );
        }
        expect(
          viewFileRedirect('my talks/deck.pptx', 's1'),
          '/presentation/my%20talks/deck.pptx?serial=s1',
        );
        expect(
          viewFileRedirect('my talks/deck.odp', 's1'),
          '/presentation/my%20talks/deck.odp?serial=s1',
        );
        // Legacy binary .ppt has no reader and stays on the generic viewer.
        expect(viewFileRedirect('talks/legacy.ppt', null), isNull);
        expect(
          AppRoutes.presentationViewerPath(
            'talks/deck.pptx',
            serial: 's1',
            slide: 3,
          ),
          '/presentation/talks/deck.pptx?serial=s1&slide=3',
        );
        expect(requiredAppsForRoute('/presentation/talks/deck.pptx'), {
          AppId.files,
        });
        expect(requiredAppsForRoute('/slides/talks/deck.pptx/present'), {
          AppId.files,
          AppId.slides,
        });
        expect(requiredAppsForRoute('/slides/talks/deck.odp/present'), {
          AppId.files,
          AppId.slides,
        });
      },
    );

    test('a /view link to a workbook opens the workbook viewer', () {
      for (final name in [
        'budget.xlsx',
        'BUDGET.XLSM',
        'calc.ods',
        'legacy.xls',
      ]) {
        expect(
          viewFileRedirect('finances/$name', null),
          '/workbook/finances/$name',
          reason: name,
        );
      }
      expect(
        viewFileRedirect('my finances/q1 budget.xlsx', 's1'),
        '/workbook/my%20finances/q1%20budget.xlsx?serial=s1',
      );
      expect(requiredAppsForRoute('/workbook/finances/budget.xlsx'), {
        AppId.files,
      });
    });

    test('the viewer paths encode the path and carry the serial', () {
      for (final (build, path, serial, want) in [
        (
          AppRoutes.codeViewerPath,
          '/my app/main.go',
          null,
          '/code/my%20app/main.go',
        ),
        (
          AppRoutes.codeViewerPath,
          'logs/server.log',
          'usb 1',
          '/code/logs/server.log?serial=usb+1',
        ),
        (
          AppRoutes.markdownViewerPath,
          '/my notes/read me.md',
          null,
          '/markdown/my%20notes/read%20me.md',
        ),
        (
          AppRoutes.markdownViewerPath,
          'a/b.md',
          'usb 1',
          '/markdown/a/b.md?serial=usb+1',
        ),
        (
          AppRoutes.documentViewerPath,
          '/my papers/cover letter.docx',
          null,
          '/document/my%20papers/cover%20letter.docx',
        ),
        (
          AppRoutes.documentViewerPath,
          'papers/cv.odt',
          'usb 1',
          '/document/papers/cv.odt?serial=usb+1',
        ),
        (
          AppRoutes.workbookViewerPath,
          '/my finances/q1 budget.xlsx',
          null,
          '/workbook/my%20finances/q1%20budget.xlsx',
        ),
        (
          AppRoutes.workbookViewerPath,
          'finances/macros.xlsm',
          'usb 1',
          '/workbook/finances/macros.xlsm?serial=usb+1',
        ),
        (
          AppRoutes.presentationViewerPath,
          '/my talks/q1 review.pptx',
          null,
          '/presentation/my%20talks/q1%20review.pptx',
        ),
        (
          AppRoutes.presentationViewerPath,
          'talks/deck.pptm',
          'usb 1',
          '/presentation/talks/deck.pptm?serial=usb+1',
        ),
        (
          AppRoutes.modelViewerPath,
          '/my prints/part one.stl',
          null,
          '/model/my%20prints/part%20one.stl',
        ),
        (
          AppRoutes.modelViewerPath,
          'a/b.obj',
          'usb 1',
          '/model/a/b.obj?serial=usb+1',
        ),
        (
          AppRoutes.gcodeViewerPath,
          '/my prints/cup one.gcode',
          null,
          '/gcode/my%20prints/cup%20one.gcode',
        ),
        (
          AppRoutes.gcodeViewerPath,
          'a/b.gco',
          'usb 1',
          '/gcode/a/b.gco?serial=usb+1',
        ),
      ]) {
        expect(build(path, serial: serial), want, reason: path);
      }
    });

    test('sends a folder and an archive to the file browser', () {
      expect(viewFileRedirect('photos/2024', null), '/files/photos/2024');
      expect(
        viewFileRedirect('backups/old.zip', 's1'),
        '/files/backups/old.zip?serial=s1',
      );
    });

    test('the app routes /view to the file viewer', () {
      expect(
        AppRoutes.viewFilePath('my photos/beach 1.jpg', serial: 's1'),
        '/view/my%20photos/beach%201.jpg?serial=s1',
      );
    });

    testWidgets('a signed-out link comes back after signing in', (
      tester,
    ) async {
      final settings = AppSettings.instance;
      mockSecureStorage();
      addTearDown(() async {
        while (settings.hosts.isNotEmpty) {
          await settings.removeHost(settings.hosts.length - 1);
        }
        await settings.setSessionToken(null);
        authStatusProbe = AuthService.checkStatus;
      });
      await settings.addHost(
        HostEntry(name: 'Home', hostAddress: 'http://view.local'),
      );
      await settings.acceptTerms();
      authStatusProbe = () async => const AuthStatus(setupComplete: true);

      const link = '/view/photos/beach%201.jpg';
      final r = GoRouter(
        initialLocation: link,
        redirect: authRedirect,
        refreshListenable: routerRefreshListenable,
        routes: [
          GoRoute(
            path: '${AppRoutes.viewFile}/:path(.*)',
            builder: (_, state) => Text('view ${state.pathParameters['path']}'),
          ),
          GoRoute(
            path: AppRoutes.files,
            builder: (_, _) => const Text('files'),
          ),
          GoRoute(
            path: AppRoutes.login,
            builder: (_, _) => const Text('login'),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();
      String at() => r.routerDelegate.currentConfiguration.uri.toString();
      expect(at(), '/login?from=${Uri.encodeComponent(link)}');

      await settings.setSessionToken('token');
      await tester.pumpAndSettle();
      expect(at(), link);
      expect(find.text('view photos/beach 1.jpg'), findsOneWidget);
    });
  });

  group('slides routes', () {
    test(
      'the app routes /slides to the list and /slides/<path> to the editor',
      () {
        final paths = router.configuration.routes
            .whereType<GoRoute>()
            .map((route) => route.path)
            .toSet();
        expect(paths, contains(AppRoutes.slides));
        expect(paths, contains('${AppRoutes.slides}/:path(.*)'));
        expect(paths, contains('${AppRoutes.slides}/:path(.*)/present'));
        // go_router takes the first route that matches, and the editor's
        // pattern matches a presenting URL too.
        final list = paths.toList();
        expect(
          list.indexOf('${AppRoutes.slides}/:path(.*)/present'),
          lessThan(list.indexOf('${AppRoutes.slides}/:path(.*)')),
        );
      },
    );

    test('slidePresent encodes the path and carries the serial and slide', () {
      expect(
        AppRoutes.slidePresent('/my deck.qslide'),
        '/slides/my%20deck.qslide/present',
      );
      expect(
        AppRoutes.slidePresent('talks/q1.qslide', serial: 's 1', slide: 3),
        '/slides/talks/q1.qslide/present?serial=s+1&slide=3',
      );
    });

    testWidgets('a presenting link opens the presentation at its slide', (
      tester,
    ) async {
      final link = AppRoutes.slidePresent(
        'talks/present.qslide',
        serial: 's1',
        slide: 2,
      );
      final r = GoRouter(
        initialLocation: link,
        routes: [
          slidePresentRoute(
            builder: (filePath, serial, startIndex, _) =>
                Text('present $filePath $serial $startIndex'),
          ),
          GoRoute(
            path: '${AppRoutes.slides}/:path(.*)',
            builder: (_, state) =>
                Text('editor ${state.pathParameters['path']}'),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();
      expect(find.text('present talks/present.qslide s1 1'), findsOneWidget);

      r.go(AppRoutes.slideFile('talks/present.qslide'));
      await tester.pumpAndSettle();
      expect(find.text('editor talks/present.qslide'), findsOneWidget);
    });

    testWidgets('an editor link opens the presentation at its slide (#2900)', (
      tester,
    ) async {
      final r = GoRouter(
        initialLocation: AppRoutes.slideFile(
          'talks/edit.qslide',
          serial: 's1',
          slide: 3,
        ),
        routes: [
          slideEditorRoute(
            builder: (filePath, serial, startIndex) =>
                Text('editor $filePath $serial $startIndex'),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();
      expect(find.text('editor talks/edit.qslide s1 2'), findsOneWidget);

      r.go(AppRoutes.slideFile('talks/edit.qslide'));
      await tester.pumpAndSettle();
      expect(find.text('editor talks/edit.qslide  0'), findsOneWidget);
    });

    testWidgets('a signed-out presentation link comes back after signing in', (
      tester,
    ) async {
      final settings = AppSettings.instance;
      mockSecureStorage();
      addTearDown(() async {
        while (settings.hosts.isNotEmpty) {
          await settings.removeHost(settings.hosts.length - 1);
        }
        await settings.setSessionToken(null);
        authStatusProbe = AuthService.checkStatus;
      });
      await settings.addHost(
        HostEntry(name: 'Home', hostAddress: 'http://slides.local'),
      );
      await settings.acceptTerms();
      authStatusProbe = () async => const AuthStatus(setupComplete: true);

      final link = AppRoutes.slideFile('talks/q 1.qslide', serial: 's1');
      final r = GoRouter(
        initialLocation: link,
        redirect: authRedirect,
        refreshListenable: routerRefreshListenable,
        routes: [
          GoRoute(
            path: '${AppRoutes.slides}/:path(.*)',
            builder: (_, state) => Text(
              'slides ${state.pathParameters['path']} '
              '${state.uri.queryParameters['serial']}',
            ),
          ),
          GoRoute(
            path: AppRoutes.files,
            builder: (_, _) => const Text('files'),
          ),
          GoRoute(
            path: AppRoutes.login,
            builder: (_, _) => const Text('login'),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();
      String at() => r.routerDelegate.currentConfiguration.uri.toString();
      expect(at(), '/login?from=${Uri.encodeComponent(link)}');

      await settings.setSessionToken('token');
      await tester.pumpAndSettle();
      expect(at(), link);
      expect(find.text('slides talks/q 1.qslide s1'), findsOneWidget);
    });

    test('landingRouteFor follows canonical priority order (#4114)', () {
      expect(landingRouteFor([AppId.vault, AppId.files]), AppRoutes.files);
      expect(landingRouteFor([AppId.vault, AppId.photos]), AppRoutes.photos);
      expect(
        landingRouteFor([AppId.vault, AppId.calendar]),
        AppRoutes.calendar,
      );
      expect(landingRouteFor([AppId.vault, AppId.docs]), AppRoutes.docs);
      expect(landingRouteFor([AppId.vault, AppId.sheets]), AppRoutes.sheets);
      expect(landingRouteFor([AppId.vault, AppId.slides]), AppRoutes.slides);
      expect(landingRouteFor([AppId.vault, AppId.books]), AppRoutes.books);
      expect(landingRouteFor([AppId.vault, AppId.chat]), AppRoutes.chat);
      expect(landingRouteFor([AppId.vault]), AppRoutes.vault);
      // Every account gained Feeds on upgrade; none starts opening on it
      // (#5325).
      expect(landingRouteFor([AppId.feeds, AppId.vault]), AppRoutes.vault);
      expect(landingRouteFor([AppId.feeds]), AppRoutes.feeds);
      expect(landingRouteFor(const []), AppRoutes.settings);
    });

    test('landingRouteFor honors chosen landingApp when granted (#4120)', () {
      expect(
        landingRouteFor([AppId.files, AppId.chat], landingApp: AppId.chat),
        AppRoutes.chat,
      );
      expect(
        landingRouteFor([AppId.files, AppId.photos], landingApp: AppId.chat),
        AppRoutes.files,
      );
      expect(
        landingRouteFor([AppId.files], landingApp: 'unknown'),
        AppRoutes.files,
      );
      expect(
        landingRouteFor(const [], landingApp: AppId.chat),
        AppRoutes.settings,
      );
      expect(
        destinationAfterSignIn(
          null,
          apps: [AppId.files, AppId.chat],
          landingApp: AppId.chat,
        ),
        AppRoutes.chat,
      );
      expect(
        destinationAfterSignIn(
          '/files',
          apps: [AppId.files, AppId.chat],
          landingApp: AppId.chat,
        ),
        '/files',
      );
    });

    test('requiredAppsForRoute maps apps, sub-paths, and viewers (#4114)', () {
      expect(requiredAppsForRoute('/files/a/b'), {AppId.files});
      expect(requiredAppsForRoute('/read/books/novel.epub'), {
        AppId.files,
        AppId.books,
      });
      for (final ext in ['cbz', 'cbr', 'cb7', 'cbt']) {
        expect(requiredAppsForRoute('/read/comics/issue1.$ext'), {
          AppId.files,
          AppId.books,
        });
        expect(requiredAppsForRoute('/view/comics/issue1.$ext'), {
          AppId.files,
          AppId.books,
        });
      }
      expect(requiredAppsForRoute('/listen/Audiobooks/Dune'), {
        AppId.files,
        AppId.books,
      });
      expect(requiredAppsForRoute('/trash/item'), {AppId.files});
      expect(requiredAppsForRoute('/music/albums/k'), {AppId.music});
      expect(requiredAppsForRoute('/photos/trips'), {AppId.photos});
      expect(requiredAppsForRoute('/videos/tv'), {AppId.videos});
      expect(requiredAppsForRoute('/feeds?feedId=4'), {AppId.feeds});
      expect(requiredAppsForRoute('/view/Movies/heat.mkv'), {
        AppId.files,
        AppId.photos,
        AppId.videos,
      });
      expect(requiredAppsForRoute('/calendar/day'), {AppId.calendar});
      expect(requiredAppsForRoute('/docs/some/file.qdoc'), {AppId.docs});
      expect(requiredAppsForRoute('/sheets/budget.qsheet'), {AppId.sheets});
      expect(requiredAppsForRoute('/slides/deck.qslide/present'), {
        AppId.slides,
      });
      expect(requiredAppsForRoute('/books'), {AppId.books});
      expect(requiredAppsForRoute('/chat/general'), {AppId.chat});
      expect(requiredAppsForRoute('/vault'), {AppId.vault});
      expect(requiredAppsForRoute('/view/book.pdf'), {
        AppId.files,
        AppId.books,
      });
      expect(requiredAppsForRoute('/view/photo.jpg'), {
        AppId.files,
        AppId.photos,
      });
      expect(requiredAppsForRoute('/view/notes.qdoc'), {
        AppId.files,
        AppId.docs,
      });
      expect(requiredAppsForRoute('/view/budget.qsheet'), {
        AppId.files,
        AppId.sheets,
      });
      expect(requiredAppsForRoute('/view/deck.qslide'), {
        AppId.files,
        AppId.slides,
      });
      expect(requiredAppsForRoute('/view/notes.txt'), {AppId.files});
      expect(requiredAppsForRoute('/settings/device'), isNull);
      expect(requiredAppsForRoute('/settings/people'), isNull);
    });

    test(
      'viewerRouteFor and viewFileRedirect follow editor app grants (#4119)',
      () {
        expect(
          viewerRouteFor('a/q1.qdoc', grantedApps: {AppId.files, AppId.docs}),
          '/docs/a/q1.qdoc',
        );
        expect(viewerRouteFor('a/q1.qdoc', grantedApps: {AppId.files}), isNull);
        expect(
          viewFileRedirect('a/q1.qdoc', 's1', grantedApps: {AppId.files}),
          isNull,
        );
        expect(
          viewFileRedirect(
            'a/q1.qdoc',
            's1',
            grantedApps: {AppId.files, AppId.docs},
          ),
          '/docs/a/q1.qdoc?serial=s1',
        );

        expect(
          viewerRouteFor(
            'a/b.qsheet',
            grantedApps: {AppId.files, AppId.sheets},
          ),
          '/sheets/a/b.qsheet',
        );
        expect(
          viewerRouteFor('a/b.qsheet', grantedApps: {AppId.files}),
          isNull,
        );
        expect(
          viewFileRedirect('a/b.qsheet', null, grantedApps: {AppId.files}),
          isNull,
        );

        expect(
          viewerRouteFor(
            'a/deck.qslide',
            from: '/files/a',
            grantedApps: {AppId.files, AppId.slides},
          ),
          '/slides/a/deck.qslide?from=/files/a',
        );
        expect(
          viewerRouteFor('a/deck.qslide', grantedApps: {AppId.files}),
          isNull,
        );
        expect(
          viewFileRedirect('a/deck.qslide', 's1', grantedApps: {AppId.files}),
          isNull,
        );

        // An EPUB opens in the reader whichever grant reached it (#4842);
        // a PDF stays on /view.
        expect(
          viewerRouteFor('books/novel.epub', grantedApps: {AppId.files}),
          '/read/books/novel.epub',
        );
        expect(
          viewerRouteFor('books/novel.epub', grantedApps: {AppId.books}),
          '/read/books/novel.epub',
        );
        expect(
          viewerRouteFor('papers/report.pdf', grantedApps: {AppId.files}),
          isNull,
        );
        expect(
          viewerRouteFor(
            'papers/report.pdf',
            grantedApps: {AppId.files, AppId.books},
          ),
          isNull,
        );
      },
    );
  });

  group('/privacy route (#3988)', () {
    final settings = AppSettings.instance;

    setUpAll(mockSecureStorage);

    Future<void> reset() async {
      while (settings.hosts.isNotEmpty) {
        await settings.removeHost(settings.hosts.length - 1);
      }
      await settings.setSessionToken(null);
      authStatusProbe = AuthService.checkStatus;
    }

    setUp(reset);
    tearDown(reset);

    test('privacySection encodes the section query parameter', () {
      expect(
        AppRoutes.privacySection('permissions'),
        '/privacy?section=permissions',
      );
      expect(AppRoutes.privacySection('security'), '/privacy?section=security');
    });

    Future<GoRouter> pumpPrivacyRouter(
      WidgetTester tester,
      String initialLocation,
    ) async {
      final r = GoRouter(
        initialLocation: initialLocation,
        redirect: authRedirect,
        refreshListenable: routerRefreshListenable,
        routes: [
          GoRoute(
            path: AppRoutes.login,
            builder: (_, _) => const Scaffold(body: Text('login')),
          ),
          GoRoute(
            path: AppRoutes.terms,
            builder: (_, _) => const Scaffold(body: Text('terms')),
          ),
          GoRoute(
            path: AppRoutes.privacy,
            builder: (_, state) => Scaffold(
              body: Text(
                'privacy:${state.uri.queryParameters[AppRoutes.privacySectionParam] ?? 'all'}',
              ),
            ),
          ),
        ],
      );
      addTearDown(r.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: r));
      await tester.pumpAndSettle();
      return r;
    }

    testWidgets('reachable with no host configured', (tester) async {
      await pumpPrivacyRouter(tester, AppRoutes.privacy);
      expect(find.text('privacy:all'), findsOneWidget);
    });

    testWidgets('reachable before terms are accepted', (tester) async {
      await settings.addHost(
        HostEntry(name: 'Home', hostAddress: 'http://quark.local'),
      );
      await pumpPrivacyRouter(tester, AppRoutes.privacySection('permissions'));
      expect(find.text('privacy:permissions'), findsOneWidget);
    });

    testWidgets('reachable while signed out after terms are accepted', (
      tester,
    ) async {
      await settings.addHost(
        HostEntry(name: 'Home', hostAddress: 'http://quark.local'),
      );
      await settings.acceptTerms();
      authStatusProbe = () async => const AuthStatus(setupComplete: true);

      await pumpPrivacyRouter(tester, AppRoutes.privacySection('security'));
      expect(find.text('privacy:security'), findsOneWidget);
    });

    testWidgets('reachable while signed in', (tester) async {
      await settings.addHost(
        HostEntry(name: 'Home', hostAddress: 'http://quark.local'),
      );
      await settings.acceptTerms();
      await settings.setSessionToken('valid-token');

      await pumpPrivacyRouter(tester, AppRoutes.privacy);
      expect(find.text('privacy:all'), findsOneWidget);
    });
  });
}

/// A tabbed page that counts how often its State is created: every creation
/// past the first is a tab switch that rebuilt the page and would refetch.
class _TabbedPage extends StatefulWidget {
  const _TabbedPage({required this.tab, required this.onTabSelected});

  final SettingsTab tab;
  final ValueChanged<SettingsTab> onTabSelected;

  @override
  State<_TabbedPage> createState() => _TabbedPageState();
}

class _TabbedPageState extends State<_TabbedPage> {
  static var created = 0;

  @override
  void initState() {
    super.initState();
    created++;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: [
        Text('tab ${widget.tab.slug}'),
        TextButton(
          key: const ValueKey('select_account'),
          onPressed: () => widget.onTabSelected(SettingsTab.account),
          child: const Text('account'),
        ),
      ],
    ),
  );
}
