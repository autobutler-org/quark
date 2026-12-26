import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_offer_controller.dart';
import 'package:quark/pages/phone_backup_offer_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/phone_backup_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_phone_backup.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// The page offering phone backup after a sign-in (#5571).
void main() {
  late FakePhoneBackup backup;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    backup = FakePhoneBackup();
  });

  Future<GoRouter> pumpPage(
    WidgetTester tester, {
    Size size = const Size(360, 640),
  }) async {
    setViewport(tester, size);
    final controller = PhoneBackupOfferController(
      backup: backup,
      account: () => (key: 'quark-ada', home: '/users/ada'),
      accountChanges: ValueNotifier(0),
      signIns: ValueNotifier(0),
      isDemo: () => false,
      hasPhotosApp: () => true,
    )..start();
    addTearDown(controller.dispose);
    final router = GoRouter(
      initialLocation: AppRoutes.phoneBackupOfferFrom('/calendar?date=x'),
      routes: [
        GoRoute(
          path: AppRoutes.phoneBackupOffer,
          builder: (context, state) => PhoneBackupOfferPage(
            from: state.uri.queryParameters[AppRoutes.loginFromParam],
            controller: controller,
          ),
        ),
        for (final path in [AppRoutes.photos, AppRoutes.calendar])
          GoRoute(path: path, builder: (_, _) => Text('at $path')),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    return router;
  }

  Uri at(GoRouter router) => router.routerDelegate.currentConfiguration.uri;

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('fits at ${size.width}', (tester) async {
      await pumpPage(tester, size: size);

      expect(find.text("Back up your phone's photos?"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Not now goes where signing in was headed', (tester) async {
    final router = await pumpPage(tester);

    await tester.tap(find.byKey(const ValueKey('invite_backup_skip')));
    await tester.pumpAndSettle();

    expect(at(router).toString(), '/calendar?date=x');
    expect(backup.settings.enabled, isFalse);
    expect((await PhoneBackupPrefs.loadOffer('quark-ada')).offered, isTrue);
  });

  testWidgets('one tap turns backup on, then Photos opens', (tester) async {
    final router = await pumpPage(tester);

    await tester.tap(find.byKey(const ValueKey('invite_backup_enable')));
    await tester.pump();
    await tester.pump();
    expect(backup.settings.enabled, isTrue);

    await tester.tap(find.byKey(const ValueKey('invite_open_photos')));
    await tester.pumpAndSettle();
    expect(at(router).path, AppRoutes.photos);
  });
}
