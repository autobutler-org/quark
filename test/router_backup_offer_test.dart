import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_offer_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/secure_storage.dart';

/// The router opens the phone backup offer after a sign-in (#5571), over the
/// app's own settings and controllers.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final settings = AppSettings.instance;
  final offer = PhoneBackupOfferController.instance;

  setUpAll(() {
    mockSecureStorage();
    SharedPreferences.setMockInitialValues({});
    offer.start();
  });

  Future<GoRouter> pumpRouter(WidgetTester tester) async {
    final router = GoRouter(
      initialLocation: AppRoutes.login,
      redirect: authRedirect,
      refreshListenable: routerRefreshListenable,
      routes: [
        for (final path in [
          AppRoutes.login,
          AppRoutes.setup,
          AppRoutes.files,
          AppRoutes.phoneBackupOffer,
        ])
          GoRoute(
            path: path,
            builder: (_, _) => Scaffold(body: Text(path)),
          ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    return router;
  }

  Uri at(GoRouter router) => router.routerDelegate.currentConfiguration.uri;

  /// Lets the sign-in's reads of real async storage finish.
  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> useQuark(String name) async {
    await settings.addHost(
      HostEntry(name: name, hostAddress: 'https://$name.local'),
    );
    await settings.setActiveIndex(settings.hosts.length - 1);
    await settings.acceptTerms();
  }

  testWidgets('a password sign-in is offered backup, once', (tester) async {
    authStatusProbe = () async => throw Exception('not asked');
    addTearDown(() => authStatusProbe = AuthService.checkStatus);
    await tester.runAsync(() => useQuark('ada-quark'));
    final router = await pumpRouter(tester);
    expect(at(router).path, AppRoutes.login);

    await tester.runAsync(
      () => AuthService.acceptSession(
        const LoginResult(sessionToken: 'token', username: 'ada'),
      ),
    );
    await settle(tester);
    // The Quark has not said yet which apps ada holds.
    expect(at(router).path, AppRoutes.files);

    settings.setApps([AppId.files, AppId.photos]);
    await settle(tester);
    expect(at(router).path, AppRoutes.phoneBackupOffer);
    expect(at(router).queryParameters, {'from': AppRoutes.files});

    await tester.runAsync(offer.markOffered);
    router.go(AppRoutes.files);
    await settle(tester);
    expect(at(router).path, AppRoutes.files);

    await tester.runAsync(
      () => AuthService.acceptSession(
        const LoginResult(sessionToken: 'token-2', username: 'ada'),
      ),
    );
    await settle(tester);
    expect(at(router).path, AppRoutes.files);
  });

  testWidgets('an owner is offered it after setup, not during', (tester) async {
    await tester.runAsync(() => useQuark('new-quark'));
    await tester.runAsync(() async {
      await settings.setSessionToken('token');
      await settings.setUsername('owner');
    });
    settings.setApps([AppId.files, AppId.photos]);
    final router = await pumpRouter(tester);
    router.go(AppRoutes.setup);
    await settle(tester);
    expect(at(router).path, AppRoutes.setup);

    await tester.runAsync(settings.welcomeNewOwner);
    router.go(AppRoutes.files);
    await settle(tester);
    expect(at(router).path, AppRoutes.phoneBackupOffer);
  });
}
