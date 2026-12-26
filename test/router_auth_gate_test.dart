import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/pages/terms_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/utils/error_text.dart';

import 'support/secure_storage.dart';

/// #1624: accepting terms navigated to /files and left it to [authRedirect] to
/// move the user on to login. That redirect swallowed every failure of the
/// status call and returned "stay put", so a transient connection failure at
/// exactly that moment stranded a signed-out user on a file browser that could
/// only render errors.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // The session token lives in secure storage on native platforms, and
    // there's no plugin behind it in a unit test.
    mockSecureStorage();
  });

  final settings = AppSettings.instance;

  Future<void> clearHosts() async {
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
  }

  setUp(() async {
    await clearHosts();
    settings.clearApps();
    settings.clearLandingApp();
    resetRouterLandingState();
    authStatusProbe = AuthService.checkStatus;
  });

  tearDown(() async {
    await clearHosts();
    settings.clearApps();
    settings.clearLandingApp();
    resetRouterLandingState();
    authStatusProbe = AuthService.checkStatus;
  });

  /// Acceptance is recorded per host address and the singleton keeps that set
  /// for the whole run, so every test needs a Quark it has never seen.
  var hostSerial = 0;
  Future<void> addUnacceptedHost() async {
    hostSerial++;
    await settings.addHost(
      HostEntry(
        name: 'Quark $hostSerial',
        hostAddress: 'https://quark-$hostSerial.local',
      ),
    );
  }

  /// The real gate over stub pages, so the test drives the actual rules
  /// without mounting the whole app.
  Future<GoRouter> pumpGatedRouter(
    WidgetTester tester, {
    String initialLocation = AppRoutes.files,
  }) async {
    final router = GoRouter(
      initialLocation: initialLocation,
      redirect: authRedirect,
      refreshListenable: routerRefreshListenable,
      routes: [
        GoRoute(
          path: AppRoutes.files,
          builder: (_, _) => const Scaffold(body: Text('files')),
        ),
        GoRoute(
          path: AppRoutes.photos,
          builder: (_, _) => const Scaffold(body: Text('photos')),
        ),
        GoRoute(
          path: AppRoutes.calendar,
          builder: (_, _) => const Scaffold(body: Text('calendar')),
        ),
        GoRoute(
          path: AppRoutes.docs,
          builder: (_, _) => const Scaffold(body: Text('docs')),
        ),
        GoRoute(
          path: '${AppRoutes.docs}/:path(.*)',
          builder: (_, state) =>
              Scaffold(body: Text('doc ${state.pathParameters['path']}')),
        ),
        GoRoute(
          path: AppRoutes.sheets,
          builder: (_, _) => const Scaffold(body: Text('sheets')),
        ),
        GoRoute(
          path: '${AppRoutes.sheets}/:path(.*)',
          builder: (_, state) =>
              Scaffold(body: Text('sheet ${state.pathParameters['path']}')),
        ),
        GoRoute(
          path: AppRoutes.slides,
          builder: (_, _) => const Scaffold(body: Text('slides')),
        ),
        GoRoute(
          path: '${AppRoutes.slides}/:path(.*)',
          builder: (_, state) =>
              Scaffold(body: Text('slide ${state.pathParameters['path']}')),
        ),
        GoRoute(
          path: '${AppRoutes.viewFile}/:path(.*)',
          redirect: (_, state) => viewFileRedirect(
            state.pathParameters['path'] ?? '',
            state.uri.queryParameters['serial'],
          ),
          builder: (_, state) =>
              Scaffold(body: Text('view ${state.pathParameters['path']}')),
        ),
        GoRoute(
          path: AppRoutes.books,
          builder: (_, _) => const Scaffold(body: Text('books')),
        ),
        GoRoute(
          path: AppRoutes.trash,
          builder: (_, _) => const Scaffold(body: Text('trash')),
        ),
        GoRoute(
          path: AppRoutes.chat,
          builder: (_, _) => const Scaffold(body: Text('chat')),
        ),
        GoRoute(
          path: AppRoutes.login,
          builder: (_, _) => const Scaffold(body: Text('login')),
        ),
        GoRoute(
          path: AppRoutes.setup,
          builder: (_, _) => const Scaffold(body: Text('setup')),
        ),
        GoRoute(
          path: AppRoutes.settings,
          builder: (_, _) => const Scaffold(body: Text('settings')),
        ),
        GoRoute(
          path: AppRoutes.vault,
          builder: (_, _) => const Scaffold(body: Text('vault')),
        ),
        ...adminAliases,
        GoRoute(
          path: '${AppRoutes.settings}/:tab',
          builder: (_, state) =>
              Scaffold(body: Text('admin ${state.pathParameters['tab']}')),
        ),
        GoRoute(
          path: '${AppRoutes.chat}/:channelId',
          builder: (_, state) =>
              Scaffold(body: Text('chat ${state.pathParameters['channelId']}')),
        ),
        GoRoute(path: AppRoutes.terms, builder: (_, _) => const TermsPage()),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    return router;
  }

  group('accepting terms lands on', () {
    setUp(addUnacceptedHost);

    testWidgets('login, when the Quark is set up and reachable', (
      tester,
    ) async {
      authStatusProbe = () async => const AuthStatus(setupComplete: true);

      await pumpGatedRouter(tester);
      expect(find.text('I Agree'), findsOneWidget);

      await tester.tap(find.text('I Agree'));
      await tester.pumpAndSettle();

      expect(find.text('login'), findsOneWidget);
      expect(find.text('files'), findsNothing);
    });

    testWidgets('login, even when the status call fails at that moment', (
      tester,
    ) async {
      authStatusProbe = () async => throw Exception('connection refused');

      await pumpGatedRouter(tester);
      await tester.tap(find.text('I Agree'));
      await tester.pumpAndSettle();

      expect(find.text('login'), findsOneWidget);
      expect(find.text('files'), findsNothing);
    });

    testWidgets('setup, for a Quark nobody has claimed yet', (tester) async {
      authStatusProbe = () async => const AuthStatus(setupComplete: false);

      await pumpGatedRouter(tester);
      await tester.tap(find.text('I Agree'));
      await tester.pumpAndSettle();

      expect(find.text('setup'), findsOneWidget);
    });

    testWidgets('files, when a session already exists', (tester) async {
      await settings.setSessionToken('a-token');
      addTearDown(() => settings.setSessionToken(null));
      authStatusProbe = () async =>
          throw StateError('must not probe with a live session');

      await pumpGatedRouter(tester);
      await tester.tap(find.text('I Agree'));
      await tester.pumpAndSettle();

      expect(find.text('files'), findsOneWidget);
    });
  });

  group('an unreachable Quark does not strand a signed-out user', () {
    setUp(() async {
      await addUnacceptedHost();
      await settings.acceptTerms();
      authStatusProbe = () async => throw Exception('connection refused');
    });

    testWidgets('/files redirects to login rather than rendering errors', (
      tester,
    ) async {
      await pumpGatedRouter(tester);

      expect(find.text('login'), findsOneWidget);
      expect(find.text('files'), findsNothing);
    });

    // #1639: settings stays behind the auth gate like every other route.
    testWidgets('settings still redirects to login, not around the gate', (
      tester,
    ) async {
      final router = await pumpGatedRouter(tester);
      expect(find.text('login'), findsOneWidget);

      router.push(AppRoutes.settings);
      await tester.pumpAndSettle();

      expect(find.text('settings'), findsNothing);
      expect(find.text('login'), findsOneWidget);
    });
  });

  // #1645: the stored token was restored on launch but never consulted, because
  // /login sat in publicRoutes and returned null unconditionally.
  group('a stored session survives a restart', () {
    setUp(() async {
      await addUnacceptedHost();
      await settings.acceptTerms();
    });

    testWidgets('landing on login with a token goes straight to files', (
      tester,
    ) async {
      await settings.setSessionToken('a-token');
      addTearDown(() => settings.setSessionToken(null));
      authStatusProbe = () async =>
          throw StateError('must not probe with a live session');

      await pumpGatedRouter(tester, initialLocation: AppRoutes.login);

      expect(find.text('files'), findsOneWidget);
      expect(find.text('login'), findsNothing);
    });

    testWidgets('without a token the login page still shows', (tester) async {
      authStatusProbe = () async => const AuthStatus(setupComplete: true);

      await pumpGatedRouter(tester, initialLocation: AppRoutes.login);

      expect(find.text('login'), findsOneWidget);
    });

    // The self-heal the optimistic skip relies on: a 401 clears the token,
    // which fires the refresh listenable and re-runs the gate.
    testWidgets('a token cleared by a 401 lands back on login', (tester) async {
      await settings.setSessionToken('a-stale-token');
      addTearDown(() => settings.setSessionToken(null));
      authStatusProbe = () async => const AuthStatus(setupComplete: true);

      await pumpGatedRouter(tester, initialLocation: AppRoutes.login);
      expect(find.text('files'), findsOneWidget);

      await settings.setSessionToken(null);
      await tester.pumpAndSettle();

      expect(find.text('login'), findsOneWidget);
      expect(find.text('files'), findsNothing);
    });
  });

  // The reported bug: signed into one Quark, switch to another you have never
  // signed into. Against a reachable Quark the 401 sorted it out; an
  // unreachable one never answers, so the old host's token stood and every
  // page rendered failures instead of the gate sending the user to login.
  group('switching to a Quark you are not signed into', () {
    late HostEntry signedIn;

    setUp(() async {
      await addUnacceptedHost();
      await settings.acceptTerms();
      signedIn = settings.hosts.single;
      await settings.setSessionToken('a-token');
      // The second Quark: terms accepted so the terms gate is not what fires,
      // and no session, because the user has never signed into it.
      await addUnacceptedHost();
      await settings.acceptTerms();
    });

    tearDown(() => settings.setSessionToken(null));

    testWidgets('lands on login even when that Quark is unreachable', (
      tester,
    ) async {
      authStatusProbe = () async => throw Exception('connection refused');

      // Back to the signed-in Quark to start, as the user was.
      await settings.setActiveIndex(0);
      await pumpGatedRouter(tester);
      expect(find.text('files'), findsOneWidget);

      await settings.setActiveIndex(1);
      await tester.pumpAndSettle();

      expect(find.text('login'), findsOneWidget);
      expect(find.text('files'), findsNothing);
    });

    testWidgets('switching back restores the session on the first Quark', (
      tester,
    ) async {
      authStatusProbe = () async => throw Exception('connection refused');

      await settings.setActiveIndex(1);
      await pumpGatedRouter(tester);
      expect(find.text('login'), findsOneWidget);

      await settings.setActiveIndex(0);
      await tester.pumpAndSettle();

      expect(find.text('files'), findsOneWidget);
      expect(settings.sessionTokenFor(signedIn.hostAddress), 'a-token');
    });
  });

  // #1827: a Quark with no accounts yet stranded the user on /login. The
  // setup-vs-login decision only ran for a signed-out user landing on a
  // protected route, because /login sat in publicRoutes and returned null,
  // so the sign-in form could only ever answer "invalid credentials".
  group('a Quark nobody has claimed yet', () {
    setUp(() async {
      await addUnacceptedHost();
      await settings.acceptTerms();
    });

    // The reported bug.
    testWidgets('sends a user landing on login to setup', (tester) async {
      authStatusProbe = () async => const AuthStatus(setupComplete: false);

      await pumpGatedRouter(tester, initialLocation: AppRoutes.login);

      expect(find.text('setup'), findsOneWidget);
      expect(find.text('login'), findsNothing);
    });

    testWidgets('a set-up Quark leaves the user on login, with no loop', (
      tester,
    ) async {
      authStatusProbe = () async => const AuthStatus(setupComplete: true);

      await pumpGatedRouter(tester, initialLocation: AppRoutes.login);

      expect(find.text('login'), findsOneWidget);
      expect(find.text('setup'), findsNothing);
    });

    // The probe is best-effort. When it cannot answer, login is still the
    // right screen — the sign-in form's manual "set up this Quark" link is
    // what covers this case, not a redirect.
    testWidgets('a failed probe leaves the user on login', (tester) async {
      authStatusProbe = () async => throw Exception('connection refused');

      await pumpGatedRouter(tester, initialLocation: AppRoutes.login);

      expect(find.text('login'), findsOneWidget);
      expect(find.text('setup'), findsNothing);
    });

    // The repro from the report: sitting on /login, pick an unclaimed Quark.
    // Host selection only calls setState, so the redirect is what has to
    // notice — activeHostNotifier is in routerRefreshListenable.
    testWidgets('switching to it from login goes to setup', (tester) async {
      var setupComplete = true;
      authStatusProbe = () async => AuthStatus(setupComplete: setupComplete);

      // A second Quark, terms accepted, that turns out to have no accounts.
      await addUnacceptedHost();
      await settings.acceptTerms();
      await settings.setActiveIndex(0);

      await pumpGatedRouter(tester, initialLocation: AppRoutes.login);
      expect(find.text('login'), findsOneWidget);

      setupComplete = false;
      await settings.setActiveIndex(1);
      await tester.pumpAndSettle();

      expect(find.text('setup'), findsOneWidget);
      expect(find.text('login'), findsNothing);
    });
  });

  // #1928: a non-admin who typed an admin-only page's URL got a page that
  // could only show refusals. The vault was one until #3461.
  group('an admin-only page', () {
    setUp(() async {
      await addUnacceptedHost();
      await settings.acceptTerms();
      await settings.setSessionToken('a-token');
    });

    tearDown(() async {
      settings.isAdmin.value = false;
      await settings.setSessionToken(null);
    });

    // Asked of the Quark, not the unpersisted flag: it is false on every
    // launch, and an admin's deep link must still land.
    testWidgets('opens for an admin before the app has learned the role', (
      tester,
    ) async {
      settings.isAdmin.value = false;
      authStatusProbe = () async =>
          const AuthStatus(setupComplete: true, username: 'ada', isAdmin: true);

      await pumpGatedRouter(
        tester,
        initialLocation: AppRoutes.settingsTab(SettingsTab.people),
      );

      expect(find.text('admin people'), findsOneWidget);
      expect(find.text(Errors.adminOnly), findsNothing);
    });

    // #3461: every account has its own vault now.
    testWidgets('the vault is not one: it opens for a member', (tester) async {
      authStatusProbe = () async =>
          const AuthStatus(setupComplete: true, username: 'bob');

      await pumpGatedRouter(tester, initialLocation: AppRoutes.vault);

      expect(find.text('vault'), findsOneWidget);
      expect(find.text(Errors.adminOnly), findsNothing);
    });

    // #2477: the redirect was silent, so someone following an admin's link
    // just found themselves in Files with no idea why.
    testWidgets('tells a non-admin why they landed on files', (tester) async {
      authStatusProbe = () async =>
          const AuthStatus(setupComplete: true, username: 'bob');

      await pumpGatedRouter(
        tester,
        initialLocation: AppRoutes.settingsTab(SettingsTab.people),
      );

      expect(find.text('files'), findsOneWidget);
      expect(find.text(Errors.adminOnly), findsOneWidget);
    });

    testWidgets('sends the user to files when the Quark cannot say', (
      tester,
    ) async {
      authStatusProbe = () async => throw Exception('connection refused');

      await pumpGatedRouter(
        tester,
        initialLocation: AppRoutes.settingsTab(SettingsTab.people),
      );

      expect(find.text('files'), findsOneWidget);
    });

    testWidgets('moves a demoted admin off the page', (tester) async {
      var isAdmin = true;
      authStatusProbe = () async =>
          AuthStatus(setupComplete: true, username: 'ada', isAdmin: isAdmin);
      settings.isAdmin.value = true;

      await pumpGatedRouter(
        tester,
        initialLocation: AppRoutes.settingsTab(SettingsTab.people),
      );
      expect(find.text('admin people'), findsOneWidget);

      isAdmin = false;
      settings.isAdmin.value = false;
      await tester.pumpAndSettle();

      expect(find.text('files'), findsOneWidget);
      expect(find.text('admin people'), findsNothing);
    });

    // #1662, #4152, #4213: the old Users page's paths and System's People
    // tab land on People, gated there.
    testWidgets(
      'legacy Users and System People paths open People for an admin',
      (tester) async {
        authStatusProbe = () async => const AuthStatus(
          setupComplete: true,
          username: 'ada',
          isAdmin: true,
        );

        final router = await pumpGatedRouter(
          tester,
          initialLocation: AppRoutes.users,
        );
        for (final legacy in [
          AppRoutes.users,
          '/users/groups',
          '/system/people',
        ]) {
          router.go(legacy);
          await tester.pumpAndSettle();
          expect(find.text('admin people'), findsOneWidget, reason: legacy);
          expect(
            router.routerDelegate.currentConfiguration.uri.path,
            '/settings/people',
            reason: legacy,
          );
        }
      },
    );

    testWidgets('/system/people sends a non-admin to files', (tester) async {
      authStatusProbe = () async =>
          const AuthStatus(setupComplete: true, username: 'bob');

      await pumpGatedRouter(tester, initialLocation: '/system/people');

      expect(find.text('files'), findsOneWidget);
      expect(find.text('admin people'), findsNothing);
      expect(find.text(Errors.adminOnly), findsOneWidget);
    });
  });

  // #4151, #4152: every section of Settings that looks after the whole Quark
  // offers a member nothing to do, so it is admin-only, but Jobs: the jobs
  // badge sends every account there to watch its own uploads and jobs.
  // #5166: they were the tabs of the Quark admin page.
  group("Settings' sections for the whole Quark", () {
    setUp(() async {
      await addUnacceptedHost();
      await settings.acceptTerms();
      await settings.setSessionToken('a-token');
    });

    tearDown(() => settings.setSessionToken(null));

    testWidgets('opens personal sections for a member', (tester) async {
      authStatusProbe = () async =>
          const AuthStatus(setupComplete: true, username: 'bob');

      final router = await pumpGatedRouter(
        tester,
        initialLocation: AppRoutes.settingsTab(SettingsTab.device),
      );
      for (final tab in const [
        SettingsTab.appearance,
        SettingsTab.device,
        SettingsTab.apps,
        SettingsTab.account,
        SettingsTab.about,
      ]) {
        router.go(AppRoutes.settingsTab(tab));
        await tester.pumpAndSettle();
        expect(
          find.text('admin ${tab.slug}'),
          findsOneWidget,
          reason: tab.slug,
        );
        expect(find.text(Errors.adminOnly), findsNothing, reason: tab.slug);
      }
    });

    testWidgets('sends a member on admin-only sections to files, saying why', (
      tester,
    ) async {
      authStatusProbe = () async =>
          const AuthStatus(setupComplete: true, username: 'bob');

      final router = await pumpGatedRouter(
        tester,
        initialLocation: AppRoutes.settingsTab(SettingsTab.health),
      );
      expect(find.text('files'), findsOneWidget);
      expect(find.text('admin health'), findsNothing);
      expect(find.text(Errors.adminOnly), findsOneWidget);

      router.go(AppRoutes.settingsTab(SettingsTab.maintenance));
      await tester.pumpAndSettle();
      expect(find.text('files'), findsOneWidget);
      expect(find.text('admin maintenance'), findsNothing);
      expect(find.text(Errors.adminOnly), findsOneWidget);
    });

    testWidgets('opens admin-only sections for an admin', (tester) async {
      authStatusProbe = () async =>
          const AuthStatus(setupComplete: true, username: 'ada', isAdmin: true);

      final router = await pumpGatedRouter(
        tester,
        initialLocation: AppRoutes.settingsTab(SettingsTab.health),
      );
      for (final tab in const [
        SettingsTab.health,
        SettingsTab.people,
        SettingsTab.storage,
        SettingsTab.network,
        SettingsTab.maintenance,
      ]) {
        router.go(AppRoutes.settingsTab(tab));
        await tester.pumpAndSettle();
        expect(
          find.text('admin ${tab.slug}'),
          findsOneWidget,
          reason: tab.slug,
        );
      }
    });

    // The jobs badge sends every account here, and so did old links to
    // System's Jobs tab (#4213).
    testWidgets('opens jobs for a member from /system/jobs', (tester) async {
      authStatusProbe = () async =>
          const AuthStatus(setupComplete: true, username: 'bob');

      await pumpGatedRouter(tester, initialLocation: '/system/jobs');

      expect(find.text('admin jobs'), findsOneWidget);
      expect(find.text(Errors.adminOnly), findsNothing);
    });

    testWidgets('sends a member on the bare path to files', (tester) async {
      authStatusProbe = () async =>
          const AuthStatus(setupComplete: true, username: 'bob');

      await pumpGatedRouter(tester, initialLocation: AppRoutes.admin);

      expect(find.text('files'), findsOneWidget);
      expect(find.text(Errors.adminOnly), findsOneWidget);
    });
  });

  testWidgets('a signed-out user on an admin-only page goes to login', (
    tester,
  ) async {
    await addUnacceptedHost();
    await settings.acceptTerms();
    authStatusProbe = () async => const AuthStatus(setupComplete: true);

    await pumpGatedRouter(
      tester,
      initialLocation: AppRoutes.settingsTab(SettingsTab.people),
    );

    expect(find.text('login'), findsOneWidget);
  });

  // #3257: a new user opening a chat link went through terms and sign-in and
  // landed on Files, because the terms gate dropped where they were headed.
  group('the first-run gates return to the route opened', () {
    tearDown(() async {
      await settings.setSessionToken(null);
    });

    testWidgets('through terms and sign-in', (tester) async {
      await addUnacceptedHost();
      authStatusProbe = () async => const AuthStatus(setupComplete: true);

      await pumpGatedRouter(tester, initialLocation: '/chat/7');
      expect(find.text('I Agree'), findsOneWidget);

      await tester.tap(find.text('I Agree'));
      await tester.pumpAndSettle();
      expect(find.text('login'), findsOneWidget);

      // Signing in stores the session, which re-runs the gate on /login.
      await settings.setSessionToken('a-token');
      await tester.pumpAndSettle();

      expect(find.text('chat 7'), findsOneWidget);
      expect(find.text('files'), findsNothing);
    });

    testWidgets('through terms alone, with a session already stored', (
      tester,
    ) async {
      await addUnacceptedHost();
      await settings.setSessionToken('a-token');
      authStatusProbe = () async =>
          throw StateError('must not probe with a live session');

      await pumpGatedRouter(tester, initialLocation: '/chat/7');
      await tester.tap(find.text('I Agree'));
      await tester.pumpAndSettle();

      expect(find.text('chat 7'), findsOneWidget);
    });

    test('a link to another site is not followed', () {
      expect(
        destinationAfterSignIn('https://evil.example/chat'),
        AppRoutes.files,
      );
    });
  });

  // The terms gate runs ahead of everything, so an unaccepted Quark sees terms
  // rather than the login page it would otherwise be sent to.
  testWidgets('settings still requires terms for the active Quark', (
    tester,
  ) async {
    await addUnacceptedHost();
    authStatusProbe = () async => const AuthStatus(setupComplete: true);

    await pumpGatedRouter(tester, initialLocation: AppRoutes.settings);

    expect(find.text('I Agree'), findsOneWidget);
    expect(find.text('settings'), findsNothing);
  });

  group('app grant gating and landing routes (#4114)', () {
    setUp(() async {
      await addUnacceptedHost();
      await settings.acceptTerms();
      await settings.setSessionToken('a-token');
    });

    tearDown(() async {
      settings.clearApps();
      settings.clearLandingApp();
      settings.isAdmin.value = false;
      await settings.setSessionToken(null);
    });

    testWidgets('chat-only sign-in lands on chat without error snackbar', (
      tester,
    ) async {
      settings.setApps([AppId.chat]);

      await pumpGatedRouter(tester, initialLocation: AppRoutes.login);

      expect(find.text('chat'), findsOneWidget);
      expect(find.text('files'), findsNothing);
      expect(find.text(Errors.appNotGranted), findsNothing);
    });

    testWidgets('zero-app sign-in lands on settings without error snackbar', (
      tester,
    ) async {
      settings.setApps(const []);

      await pumpGatedRouter(tester, initialLocation: AppRoutes.login);

      expect(find.text('settings'), findsOneWidget);
      expect(find.text(Errors.appNotGranted), findsNothing);
    });

    testWidgets('allowed deep link wins after sign-in', (tester) async {
      settings.setApps([AppId.chat]);

      await pumpGatedRouter(
        tester,
        initialLocation: AppRoutes.loginFrom('/chat/7'),
      );

      expect(find.text('chat 7'), findsOneWidget);
    });

    testWidgets('disallowed deep link redirects to landing and says why', (
      tester,
    ) async {
      settings.setApps([AppId.chat]);

      await pumpGatedRouter(
        tester,
        initialLocation: AppRoutes.loginFrom('/docs/some/file.qdoc'),
      );

      expect(find.text('chat'), findsOneWidget);
      expect(find.text(Errors.appNotGranted), findsOneWidget);
    });

    testWidgets('blocks typed URLs to disallowed apps and sub-paths', (
      tester,
    ) async {
      settings.setApps([AppId.chat]);

      for (final blocked in [
        '/docs/some/file.qdoc',
        AppRoutes.trash,
        AppRoutes.files,
      ]) {
        await pumpGatedRouter(tester, initialLocation: blocked);
        expect(find.text('chat'), findsOneWidget, reason: blocked);
        expect(
          find.text(Errors.appNotGranted),
          findsOneWidget,
          reason: blocked,
        );
      }
    });

    testWidgets('blocks chat sub-path when chat is not granted', (
      tester,
    ) async {
      settings.setApps([AppId.photos]);

      await pumpGatedRouter(tester, initialLocation: '/chat/general');

      expect(find.text('photos'), findsOneWidget);
      expect(find.text(Errors.appNotGranted), findsOneWidget);
    });

    // #5132: an admin who took every app away, from themselves or from the
    // default they follow, can still reach the accounts to put them back.
    testWidgets('an admin with no apps still opens People and Settings', (
      tester,
    ) async {
      settings.setApps(const []);
      settings.isAdmin.value = true;
      authStatusProbe = () async => const AuthStatus(
        setupComplete: true,
        username: 'ada',
        isAdmin: true,
        apps: {},
      );

      await pumpGatedRouter(
        tester,
        initialLocation: AppRoutes.settingsTab(SettingsTab.people),
      );

      expect(find.text('admin people'), findsOneWidget);
      expect(find.text(Errors.adminOnly), findsNothing);
      expect(find.text(Errors.appNotGranted), findsNothing);
    });

    testWidgets('admin-only refusal sends non-admin to their landing page', (
      tester,
    ) async {
      settings.setApps([AppId.chat]);
      authStatusProbe = () async =>
          const AuthStatus(setupComplete: true, username: 'bob');

      await pumpGatedRouter(
        tester,
        initialLocation: AppRoutes.settingsTab(SettingsTab.people),
      );

      expect(find.text('chat'), findsOneWidget);
      expect(find.text(Errors.adminOnly), findsOneWidget);
    });

    testWidgets('live app revocation moves open route to new landing page', (
      tester,
    ) async {
      settings.setApps([AppId.chat]);
      await pumpGatedRouter(tester, initialLocation: '/chat/general');
      expect(find.text('chat general'), findsOneWidget);

      settings.setApps([AppId.photos]);
      await tester.pumpAndSettle();

      expect(find.text('photos'), findsOneWidget);
      expect(find.text(Errors.appNotGranted), findsOneWidget);
    });

    testWidgets(
      'cold launch moves from files to landing silently once loaded',
      (tester) async {
        await pumpGatedRouter(tester, initialLocation: AppRoutes.login);
        expect(find.text('files'), findsOneWidget);

        settings.setApps([AppId.chat]);
        await tester.pumpAndSettle();

        expect(find.text('chat'), findsOneWidget);
        expect(find.text(Errors.appNotGranted), findsNothing);
      },
    );

    testWidgets(
      'files-only account can open /view for editor types while direct editor routes stay blocked (#4119)',
      (tester) async {
        settings.setApps([AppId.files]);

        for (final path in [
          '/view/notes.qdoc',
          '/view/budget.qsheet',
          '/view/deck.qslide',
        ]) {
          await pumpGatedRouter(tester, initialLocation: path);
          expect(find.text('view ${path.substring(6)}'), findsOneWidget);
          expect(find.text(Errors.appNotGranted), findsNothing);
        }

        for (final blocked in [
          '/docs/notes.qdoc',
          '/sheets/budget.qsheet',
          '/slides/deck.qslide',
        ]) {
          await pumpGatedRouter(tester, initialLocation: blocked);
          expect(find.text('files'), findsOneWidget, reason: blocked);
          expect(
            find.text(Errors.appNotGranted),
            findsOneWidget,
            reason: blocked,
          );
        }
      },
    );

    testWidgets(
      'account with files and docs redirects /view for .qdoc to docs editor (#4119)',
      (tester) async {
        settings.setApps([AppId.files, AppId.docs]);

        await pumpGatedRouter(tester, initialLocation: '/view/notes.qdoc');

        expect(find.text('doc notes.qdoc'), findsOneWidget);
        expect(find.text(Errors.appNotGranted), findsNothing);
      },
    );

    testWidgets(
      'account without files or editor app cannot open /view for editor types (#4119)',
      (tester) async {
        settings.setApps([AppId.chat]);

        await pumpGatedRouter(tester, initialLocation: '/view/notes.qdoc');

        expect(find.text('chat'), findsOneWidget);
        expect(find.text(Errors.appNotGranted), findsOneWidget);
      },
    );

    testWidgets(
      'chosen landingApp opens that app on sign-in without snackbar (#4120)',
      (tester) async {
        await settings.setLandingApp(AppId.chat);
        settings.setApps([AppId.files, AppId.chat]);

        await pumpGatedRouter(tester, initialLocation: AppRoutes.login);

        expect(find.text('chat'), findsOneWidget);
        expect(find.text(Errors.appNotGranted), findsNothing);
      },
    );

    testWidgets(
      'revoked landingApp falls back to automatic priority cleanly (#4120)',
      (tester) async {
        await settings.setLandingApp(AppId.chat);
        settings.setApps([AppId.files, AppId.photos]);

        await pumpGatedRouter(tester, initialLocation: AppRoutes.login);

        expect(find.text('files'), findsOneWidget);
        expect(find.text(Errors.appNotGranted), findsNothing);
      },
    );

    testWidgets(
      'deep link to /files wins over chosen landingApp after sign-in (#4120)',
      (tester) async {
        await settings.setLandingApp(AppId.chat);
        settings.setApps([AppId.files, AppId.chat]);

        await pumpGatedRouter(
          tester,
          initialLocation: AppRoutes.loginFrom(AppRoutes.files),
        );

        expect(find.text('files'), findsOneWidget);
        expect(find.text(Errors.appNotGranted), findsNothing);
      },
    );

    testWidgets(
      'cold launch starting on files bounces silently to chosen landingApp even when files is granted (#4120)',
      (tester) async {
        await pumpGatedRouter(tester, initialLocation: AppRoutes.login);
        expect(find.text('files'), findsOneWidget);

        await settings.setLandingApp(AppId.chat);
        settings.setApps([AppId.files, AppId.chat]);
        await tester.pumpAndSettle();

        expect(find.text('chat'), findsOneWidget);
        expect(find.text(Errors.appNotGranted), findsNothing);
      },
    );

    testWidgets(
      'changing landingApp does not navigate user away from current page (#4120)',
      (tester) async {
        settings.setApps([AppId.files, AppId.chat]);
        await pumpGatedRouter(tester, initialLocation: AppRoutes.settings);
        expect(find.text('settings'), findsOneWidget);

        await settings.setLandingApp(AppId.chat);
        await tester.pumpAndSettle();

        expect(find.text('settings'), findsOneWidget);
      },
    );

    testWidgets(
      'admin-only and disallowed-app refusals send user to their granted landingApp (#4120)',
      (tester) async {
        await settings.setLandingApp(AppId.chat);
        settings.setApps([AppId.files, AppId.chat]);
        authStatusProbe = () async => const AuthStatus(
          setupComplete: true,
          username: 'bob',
          apps: {AppId.files, AppId.chat},
          landingApp: AppId.chat,
          landingAppProvided: true,
        );

        await pumpGatedRouter(
          tester,
          initialLocation: AppRoutes.settingsTab(SettingsTab.people),
        );
        expect(find.text('chat'), findsOneWidget);
        expect(find.text(Errors.adminOnly), findsOneWidget);

        await pumpGatedRouter(tester, initialLocation: '/docs/notes.qdoc');
        expect(find.text('chat'), findsOneWidget);
        expect(find.text(Errors.appNotGranted), findsOneWidget);
      },
    );
  });
}
