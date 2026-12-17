import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/login_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/auth_salt.dart';
import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final stored = <String, String>{};

  setUpAll(() async {
    await ChatCrypto.load();
    chatKeysOnSignIn =
        ({
          required password,
          phraseWrapKey,
          required sessionToken,
          authSalt,
        }) async => null;
    vaultKeyFetch = ({sessionToken}) async => null;
    mockSecureStorage(stored);
  });

  final settings = AppSettings.instance;

  Future<void> clearHosts() async {
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
  }

  setUp(() async {
    stored.clear();
    await clearHosts();
    await settings.addHost(
      HostEntry(name: 'Home', hostAddress: 'http://quark.local'),
    );
    await settings.acceptTerms();
    authStatusProbe = () async => const AuthStatus(setupComplete: true);
  });

  tearDown(() async {
    await settings.setSessionToken(null);
    await clearHosts();
    authStatusProbe = AuthService.checkStatus;
    authHttpClientFactory = () => sharedHttpClient;
  });

  testWidgets(
    'LoginPage prompts for TOTP, handles invalid code, and signs in',
    (tester) async {
      setViewport(tester, const Size(1200, 1200));
      authHttpClientFactory = () => AuthSaltClient(
        MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final code = body['totpCode'] as String?;
          if (code == null) {
            return http.Response(
              jsonEncode({
                'error': 'authenticator code required',
                'code': 'totp_required',
                'totpRequired': true,
              }),
              401,
            );
          }
          if (code == '000000') {
            return http.Response(
              jsonEncode({
                'error': 'invalid authenticator code',
                'code': 'invalid_totp_code',
              }),
              401,
            );
          }
          return http.Response(
            jsonEncode({'token': 'signed-in-token', 'legacyRecovery': false}),
            200,
          );
        }),
      );

      final router = GoRouter(
        initialLocation: AppRoutes.login,
        redirect: authRedirect,
        refreshListenable: routerRefreshListenable,
        routes: [
          GoRoute(
            path: AppRoutes.files,
            builder: (_, _) => const Scaffold(body: Text('files-screen')),
          ),
          GoRoute(
            path: AppRoutes.recover,
            builder: (_, state) => Scaffold(
              body: Text('recover:${state.uri.queryParameters['username']}'),
            ),
          ),
          GoRoute(
            path: AppRoutes.login,
            builder: (context, _) => LoginPage(
              onLoginSuccess: () => context.go(AppRoutes.files),
              checkStatus: () => authStatusProbe(),
            ),
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp.router(
          theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
          routerConfig: router,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Username'),
        'alice',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Password'),
        'hunter2hunter2',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await pumpWhileDeriving(tester);
      await tester.pumpAndSettle();

      // Challenge card is shown with no session token issued yet.
      expect(find.byType(QuarkTotpChallengeCard), findsOneWidget);
      expect(settings.sessionToken, isNull);

      // Invalid code surfaces clean error copy and stays on the challenge card.
      await tester.enterText(
        find.byKey(const ValueKey('totp_challenge_code_field')),
        '000000',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('totp_challenge_submit')));
      await pumpWhileDeriving(tester);
      await tester.pumpAndSettle();

      expect(find.text(Errors.invalidTotpCode), findsOneWidget);
      expect(settings.sessionToken, isNull);

      // Valid code completes sign-in using credentials held in memory.
      await tester.enterText(
        find.byKey(const ValueKey('totp_challenge_code_field')),
        '654321',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('totp_challenge_submit')));
      await pumpWhileDeriving(tester);
      await tester.pumpAndSettle();

      expect(find.text('files-screen'), findsOneWidget);
      expect(settings.sessionToken, 'signed-in-token');
    },
  );

  testWidgets('LoginPage TOTP challenge links to recovery fallback', (
    tester,
  ) async {
    setViewport(tester, const Size(1200, 1200));
    authHttpClientFactory = () => AuthSaltClient(
      MockClient(
        (_) async => http.Response(
          jsonEncode({
            'error': 'authenticator code required',
            'code': 'totp_required',
            'totpRequired': true,
          }),
          401,
        ),
      ),
    );

    final router = GoRouter(
      initialLocation: AppRoutes.login,
      redirect: authRedirect,
      refreshListenable: routerRefreshListenable,
      routes: [
        GoRoute(
          path: AppRoutes.recover,
          builder: (_, state) => Scaffold(
            body: Text('recover:${state.uri.queryParameters['username']}'),
          ),
        ),
        GoRoute(
          path: AppRoutes.login,
          builder: (context, _) => LoginPage(
            onLoginSuccess: () {},
            checkStatus: () => authStatusProbe(),
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Username'),
      'alice',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Password'),
      'hunter2hunter2',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await pumpWhileDeriving(tester);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('totp_challenge_recover')));
    await tester.pumpAndSettle();
    expect(find.text('recover:alice'), findsOneWidget);
  });
}
