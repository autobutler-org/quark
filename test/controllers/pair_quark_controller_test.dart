// cspell:ignore COPD SQHG JNKJ EFGH IJKL MNOP
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/pair_quark_controller.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const expectedId = 'COPD-SQHG-JNKJ-C4RA';
  const otherId = 'ABCD-EFGH-IJKL-MNOP';
  const publicKey = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';

  setUpAll(mockSecureStorage);

  group('PairQuarkController (#4873)', () {
    test(
      'verifies and saves the address and pin from a scanned link',
      () async {
        final calls = <String>[];
        final controller = PairQuarkController(
          uri: Uri.parse('https://quark.local/connect?id=$expectedId'),
          isWeb: false,
          verifyPairing: (link) async {
            calls.add('verify ${link.address} ${link.quarkId}');
            return const ServerIdentity(
              name: 'Home',
              publicKey: publicKey,
              quarkId: expectedId,
            );
          },
          saveQuark: (link, identity) async {
            calls.add('save ${link.address} ${identity.publicKey}');
          },
        );
        addTearDown(controller.dispose);

        await controller.pair();

        expect(controller.done, isTrue);
        expect(controller.error, isNull);
        expect(controller.quarkName, 'Home');
        expect(calls, [
          'verify https://quark.local $expectedId',
          'save https://quark.local $publicKey',
        ]);
      },
    );

    test(
      'verifies the home address a scanned app link names (#6091)',
      () async {
        final verified = <String>[];
        final controller = PairQuarkController(
          uri: Uri.parse('quark://app/connect?h=quark.local&id=$expectedId'),
          isWeb: false,
          verifyPairing: (link) async {
            verified.add('${link.address} ${link.quarkId}');
            return const ServerIdentity(
              name: 'Home',
              publicKey: publicKey,
              quarkId: expectedId,
            );
          },
          saveQuark: (_, _) async {},
        );
        addTearDown(controller.dispose);

        await controller.pair();

        expect(controller.done, isTrue);
        expect(verified, ['https://quark.local $expectedId']);
      },
    );

    test('saves nothing on mismatch and records the mismatch error', () async {
      var saved = false;
      final controller = PairQuarkController(
        uri: Uri.parse('/connect?id=$expectedId'),
        isWeb: true,
        verifyPairing: (link) async {
          throw MessageException(
            Errors.pairingQuarkIdMismatch(
              expectedId: link.quarkId,
              presentedId: otherId,
            ),
          );
        },
        saveQuark: (_, _) async => saved = true,
      );
      addTearDown(controller.dispose);

      await controller.pair();

      expect(saved, isFalse);
      expect(controller.done, isFalse);
      expect(controller.step, ConnectQuarkStep.failed);
      expect(
        Errors.message(controller.error, 'pair with your Quark'),
        Errors.pairingQuarkIdMismatch(
          expectedId: expectedId,
          presentedId: otherId,
        ),
      );
    });

    test(
      'rejects an invalid pairing link without calling verify or save',
      () async {
        var called = false;
        final controller = PairQuarkController(
          uri: Uri.parse('https://quark.local/connect?id=bad'),
          isWeb: false,
          verifyPairing: (_) async {
            called = true;
            throw StateError('unreachable');
          },
          saveQuark: (_, _) async => called = true,
        );
        addTearDown(controller.dispose);

        await controller.pair();

        expect(called, isFalse);
        expect(controller.step, ConnectQuarkStep.failed);
        expect(
          Errors.message(controller.error, 'pair with your Quark'),
          Errors.pairingLinkInvalid,
        );
      },
    );
  });

  for (final location in [
    '${AppRoutes.connect}?id=$expectedId',
    // The Connect a device QR code, as a phone's camera hands it over (#6091).
    'quark://app${AppRoutes.connect}?h=quark.local&id=$expectedId',
  ]) {
    testWidgets('$location passes authRedirect without session or terms', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'hosts': '[]'});
      await AppSettings.instance.load();
      while (AppSettings.instance.hosts.isNotEmpty) {
        await AppSettings.instance.removeHost(
          AppSettings.instance.hosts.length - 1,
        );
      }

      final router = GoRouter(
        initialLocation: location,
        redirect: authRedirect,
        routes: [
          GoRoute(
            path: AppRoutes.connect,
            builder: (_, _) => const Scaffold(body: Text('pairing-view')),
          ),
          GoRoute(
            path: AppRoutes.login,
            builder: (_, _) => const Scaffold(body: Text('login-view')),
          ),
          GoRoute(
            path: AppRoutes.terms,
            builder: (_, _) => const Scaffold(body: Text('terms-view')),
          ),
        ],
      );
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();

      expect(find.text('pairing-view'), findsOneWidget);
    });
  }
}
