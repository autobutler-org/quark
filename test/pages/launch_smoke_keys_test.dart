import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/login_page.dart';
import 'package:quark/pages/terms_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #2065: pins the widget keys driven by `tests/launch_smoke.probe` on an
/// Android debug cold launch with no saved hosts and no reachable backend, so
/// renaming any of those keys fails unit tests before CI boots an emulator.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(mockSecureStorage);

  final settings = AppSettings.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    authStatusProbe = () =>
        Future<AuthStatus>.error(const SocketException('Connection refused'));
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    authStatusProbe = AuthService.checkStatus;
    resetRouterLandingState();
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
  });

  testWidgets(
    'Android cold launch exposes every key used by tests/launch_smoke.probe',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      setViewport(tester, const Size(412, 915));

      await settings.load();
      expect(settings.activeHost, 'http://10.0.2.2:8080');
      expect(settings.hasAcceptedTerms.value, isFalse);

      final testRouter = GoRouter(
        initialLocation: AppRoutes.login,
        redirect: authRedirect,
        routes: [
          GoRoute(path: AppRoutes.terms, builder: (_, _) => const TermsPage()),
          GoRoute(
            path: AppRoutes.login,
            builder: (_, _) =>
                LoginPage(onLoginSuccess: () {}, checkStatus: authStatusProbe),
          ),
        ],
      );
      addTearDown(testRouter.dispose);

      await tester.pumpWidget(
        MaterialApp.router(
          theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
          routerConfig: testRouter,
        ),
      );
      await tester.pumpAndSettle();

      // Step 1: First-run Terms gate renders with its Probe keys.
      final termsIntro = find.byKey(const ValueKey('terms_host_intro'));
      final termsAgree = find.byKey(const ValueKey('terms_agree'));
      expect(termsIntro, findsOneWidget);
      expect(termsAgree, findsOneWidget);

      // Step 2: Accepting terms survives an unreachable backend and lands on
      // LoginPage with every sign-in Probe key present.
      await tester.tap(termsAgree);
      await tester.pumpAndSettle();

      final loginSubmit = find.byKey(const ValueKey('login_submit'));
      final loginUsername = find.byKey(const ValueKey('login_username'));
      final loginPassword = find.byKey(const ValueKey('login_password'));
      final loginSetUp = find.byKey(const ValueKey('login_set_up_quark'));
      final loginChangeHost = find.byKey(const ValueKey('login_change_host'));

      expect(loginSubmit, findsOneWidget);
      expect(loginUsername, findsOneWidget);
      expect(loginPassword, findsOneWidget);
      expect(loginSetUp, findsOneWidget);
      expect(loginChangeHost, findsOneWidget);

      // Step 3: Toggling the host switcher reveals #host_row_0 and collapses
      // cleanly without a backend.
      await tester.tap(loginChangeHost);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('host_row_0')), findsOneWidget);

      await tester.tap(loginChangeHost);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('host_row_0')), findsNothing);

      // Step 4: Typing into #login_username works without throwing.
      await tester.enterText(loginUsername, 'smoke');
      await tester.pumpAndSettle();
      expect(find.text('smoke'), findsOneWidget);
      expect(loginSubmit, findsOneWidget);
      expect(tester.takeException(), isNull);

      debugDefaultTargetPlatformOverride = null;
    },
  );
}
