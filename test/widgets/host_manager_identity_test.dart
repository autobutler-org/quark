import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/pages/login_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/identity_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/host_dialog.dart';
import 'package:quark/widgets/host_manager.dart';
import 'package:quark/widgets/quark_connect_form.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #4873: Quark ID display in Settings > General > Backend hosts, explicit
/// re-pairing flows (Forget / Review Quark ID and Change address), pasted
/// pairing links in add-host forms, and blocked sign-in UX on LoginPage.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const home = 'https://home.local';
  const cabin = 'https://cabin.local';
  final keyA = base64Encode(Uint8List.fromList(List.filled(32, 3)));
  final keyB = base64Encode(Uint8List.fromList(List.filled(32, 4)));
  final idA = quarkIdFromPublicKeyBase64(keyA)!;
  final idB = quarkIdFromPublicKeyBase64(keyB)!;
  const viewports = {'narrow': Size(360, 640), 'wide': Size(1280, 800)};
  final settings = AppSettings.instance;

  setUpAll(mockSecureStorage);

  tearDown(() {
    pairingLinkVerifier = IdentityService.verifyPairingLink;
    hostIdentityProbe = IdentityService.probeIdentityAt;
    hostReachabilityProbe = AuthService.isReachable;
    authHttpClientFactory = () => sharedHttpClient;
    authStatusProbe = AuthService.checkStatus;
  });

  Future<void> pumpManager(
    WidgetTester tester,
    Size viewport, {
    String? pinnedKey,
  }) async {
    setViewport(tester, viewport);
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'Home', 'hostAddress': home, 'identityPublicKey': ?pinnedKey},
        {'name': 'Cabin', 'hostAddress': cabin},
      ]),
      'activeHostIndex': 0,
    });
    await settings.load();
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: HostManager())),
      ),
    );
    await tester.pump();
  }

  Future<void> openMenu(WidgetTester tester, int index) async {
    await tester.tap(find.byKey(ValueKey('host_menu_$index')));
    await tester.pumpAndSettle();
  }

  for (final MapEntry(key: name, value: viewport) in viewports.entries) {
    testWidgets('shows saved Quark name and ID in Backend hosts ($name)', (
      tester,
    ) async {
      await pumpManager(tester, viewport, pinnedKey: keyA);

      expect(find.text('Home'), findsOneWidget);
      expect(find.byKey(const ValueKey('host_quark_id_0')), findsOneWidget);
      expect(find.text('Quark ID: $idA'), findsOneWidget);
      expect(find.byKey(const ValueKey('host_quark_id_1')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'Forget Quark ID and Review Quark ID re-pin explicitly ($name)',
      (tester) async {
        await pumpManager(tester, viewport, pinnedKey: keyA);
        settings.recordIdentityMismatch(home, presentedId: idB);
        await tester.pump();

        expect(
          find.byKey(const ValueKey('host_identity_changed_0')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await openMenu(tester, 0);
        await tester.tap(
          find.byKey(const ValueKey('host_action_forget_identity_0')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('forget_identity_cancel')));
        await tester.pumpAndSettle();
        expect(settings.hasIdentityFor(home), isTrue, reason: 'canceled');

        await openMenu(tester, 0);
        await tester.tap(
          find.byKey(const ValueKey('host_action_forget_identity_0')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('forget_identity_confirm')));
        await tester.pumpAndSettle();

        expect(settings.hasIdentityFor(home), isFalse);
        expect(settings.forgottenQuarkIdFor(home), idA);
        expect(
          find.byKey(const ValueKey('host_identity_unconfirmed_0')),
          findsOneWidget,
        );

        // Present a new verified ID and review it side by side with the old one.
        settings.recordPendingIdentity(home, keyB);
        await tester.pump();

        await openMenu(tester, 0);
        await tester.tap(
          find.byKey(const ValueKey('host_action_review_identity_0')),
        );
        await tester.pumpAndSettle();

        expect(find.text(idB), findsOneWidget, reason: 'new Quark ID');
        expect(find.text(idA), findsOneWidget, reason: 'previous Quark ID');
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const ValueKey('review_identity_cancel')));
        await tester.pumpAndSettle();
        expect(settings.hasIdentityFor(home), isFalse, reason: 'canceled');

        await openMenu(tester, 0);
        await tester.tap(
          find.byKey(const ValueKey('host_action_review_identity_0')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('review_identity_confirm')));
        await tester.pumpAndSettle();

        expect(settings.pinnedIdentityFor(home), keyB);
        expect(find.text('Quark ID: $idB'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('host_identity_unconfirmed_0')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Edit locks a pinned address and Change address requires confirmation ($name)',
      (tester) async {
        await pumpManager(tester, viewport, pinnedKey: keyA);
        hostReachabilityProbe = (_) async => true;
        hostIdentityProbe = (_) async =>
            ServerIdentity(name: 'Moved', publicKey: keyB, quarkId: idB);

        // Edit only allows renaming a pinned Quark.
        await openMenu(tester, 0);
        await tester.tap(find.byKey(const ValueKey('host_action_edit_0')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('host_dialog_locked_address')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(HostDialog),
            matching: find.byType(TextField),
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        // Change address is its own explicit two-step flow when ID changes.
        await openMenu(tester, 0);
        await tester.tap(
          find.byKey(const ValueKey('host_action_change_address_0')),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('change_address_input')),
          'https://moved.local',
        );
        await tester.tap(find.byKey(const ValueKey('change_address_next')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('change_address_new_id')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('change_address_previous_id')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const ValueKey('change_address_confirm')));
        await tester.pumpAndSettle();

        expect(settings.hosts[0].hostAddress, 'https://moved.local');
        expect(settings.hosts[0].identityPublicKey, keyB);
      },
    );
  }

  group('Pasted pairing links in add-host forms (criterion 1)', () {
    testWidgets(
      'QuarkConnectForm pins on match and saves nothing on mismatch',
      (tester) async {
        SharedPreferences.setMockInitialValues({'hosts': '[]'});
        await settings.load();
        while (settings.hosts.isNotEmpty) {
          await settings.removeHost(settings.hosts.length - 1);
        }

        var connected = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: QuarkConnectForm(
                  onConnected: () => connected = true,
                  autofocus: false,
                ),
              ),
            ),
          ),
        );

        // Mismatch saves nothing and explains in plain words.
        pairingLinkVerifier = (link) async => throw MessageException(
          Errors.pairingQuarkIdMismatch(
            expectedId: link.quarkId,
            presentedId: idB,
          ),
        );
        await tester.enterText(
          find.byType(TextField),
          'https://den.local/connect?id=$idA',
        );
        await tester.tap(find.text('Connect'));
        await tester.pumpAndSettle();

        expect(connected, isFalse);
        expect(settings.hosts, isEmpty);
        expect(
          find.text(
            Errors.pairingQuarkIdMismatch(expectedId: idA, presentedId: idB),
          ),
          findsOneWidget,
        );

        // Valid pairing link saves address (not /connect?id=...) and pins key.
        pairingLinkVerifier = (_) async =>
            ServerIdentity(name: 'Den', publicKey: keyA, quarkId: idA);
        await tester.tap(find.text('Connect'));
        await tester.pump();
        await tester.pump();

        expect(connected, isTrue);
        expect(settings.hosts.single.hostAddress, 'https://den.local');
        expect(settings.hosts.single.identityPublicKey, keyA);
        expect(settings.hosts.single.name, 'Den');
      },
    );

    testWidgets(
      'HostDialog pins a pasted pairing link and never offers Save anyway on mismatch',
      (tester) async {
        final saved = <HostEntry>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  final entry = await showDialog<HostEntry>(
                    context: context,
                    builder: (_) => const HostDialog(isEdit: false),
                  );
                  if (entry != null) saved.add(entry);
                },
                child: const Text('open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        final fields = find.descendant(
          of: find.byType(HostDialog),
          matching: find.byType(TextField),
        );
        pairingLinkVerifier = (link) async => throw MessageException(
          Errors.pairingQuarkIdMismatch(
            expectedId: link.quarkId,
            presentedId: idB,
          ),
        );
        await tester.enterText(
          fields.last,
          'https://den.local/connect?id=$idA',
        );
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();

        expect(saved, isEmpty);
        expect(find.byKey(const ValueKey('host_dialog_error')), findsOneWidget);
        expect(find.text('Save anyway'), findsNothing);

        pairingLinkVerifier = (_) async =>
            ServerIdentity(name: 'Den', publicKey: keyA, quarkId: idA);
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();

        expect(saved.single.hostAddress, 'https://den.local');
        expect(saved.single.identityPublicKey, keyA);
        expect(saved.single.name, 'Den');
      },
    );
  });

  testWidgets(
    'LoginPage blocks sign-in on Quark ID mismatch with both IDs and no continue anyway',
    (tester) async {
      setViewport(tester, const Size(1200, 1200));
      SharedPreferences.setMockInitialValues({
        'hosts': jsonEncode([
          {'name': 'Home', 'hostAddress': home, 'identityPublicKey': keyA},
        ]),
        'activeHostIndex': 0,
      });
      await settings.load();
      authStatusProbe = () async => const AuthStatus(setupComplete: true);

      final requests = <String>[];
      authHttpClientFactory = () => MockClient((request) async {
        requests.add(request.url.path);
        return http.Response(
          jsonEncode({
            'name': 'Impostor',
            'publicKey': keyB,
            'fingerprint': idB,
            'signature': base64Encode(Uint8List(64)),
          }),
          200,
        );
      });

      await tester.pumpWidget(
        MaterialApp(
          home: LoginPage(
            onLoginSuccess: () {},
            checkStatus: () async => const AuthStatus(setupComplete: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Username'),
        'ada',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Password'),
        'password123',
      );
      await tester.tap(find.byKey(const ValueKey('login_submit')));
      await tester.pumpAndSettle();

      expect(requests, ['$apiBasePath/identity']);
      expect(find.textContaining(idA), findsOneWidget);
      expect(find.textContaining(idB), findsOneWidget);
      expect(find.textContaining('Continue anyway'), findsNothing);
      expect(find.textContaining('continue anyway'), findsNothing);
    },
  );
}
