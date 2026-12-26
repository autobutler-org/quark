import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/models/account_keys.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/pages/login_page.dart';
import 'package:quark/pages/recover_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/widgets/setup/recovery_phrase_step.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/auth_salt.dart';
import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #2784: a Quark claiming `legacy` or `legacyRecovery` for an account that has
/// already used keyed auth/recovery on this device prompts for explicit
/// confirmation before sending the raw password or recovery phrase.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final settings = AppSettings.instance;
  final bodies = <Map<String, dynamic>>[];
  late String expectedAuthKey;

  setUpAll(() async {
    await ChatCrypto.load();
    expectedAuthKey = await testAuthKey('secret-password');
    mockSecureStorage();
  });

  setUp(() async {
    bodies.clear();
    SharedPreferences.setMockInitialValues({});
    await settings.load();
    await settings.addHost(
      HostEntry(name: 'Home', hostAddress: 'http://quark.local'),
    );
    await settings.acceptTerms();
    authStatusProbe = () async => const AuthStatus(setupComplete: true);
    chatKeysOnSignIn =
        ({
          required password,
          phraseWrapKey,
          required sessionToken,
          authSalt,
        }) async => null;
    vaultKeyFetch = ({sessionToken}) async => null;
    chatKeysForRecovery =
        ({
          required username,
          required recoveryPhrase,
          recoveryKeys,
          newPhraseWrapKey,
          required newPassword,
          required authSalt,
        }) async => WrappedChatKeys(
          publicKeys: ChatPublicKeys(
            boxPublicKey: Uint8List(32),
            signPublicKey: Uint8List(32),
          ),
          byPassword: WrappedSecret(wrapped: Uint8List(104), salt: authSalt),
          byPhrase: null,
          kdfParams: KdfParams.standard.split,
        );
    recoveryVaultKeyFetch =
        ({required username, recoveryPhrase, recoveryKey}) async => null;
  });

  tearDown(() async {
    await settings.setSessionToken(null);
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
    authStatusProbe = AuthService.checkStatus;
    chatKeysForRecovery = ChatKeysController.instance.keysForRecovery;
    recoveryVaultKeyFetch = AuthService.fetchRecoveryVaultKey;
    authHttpClientFactory = () => sharedHttpClient;
  });

  testWidgets('LoginPage prompts before sending password for unexpected legacy '
      'claim, cancels cleanly, and sends on confirm', (tester) async {
    setViewport(tester, const Size(1200, 2400));
    await settings.recordKeyedAccount('grace', auth: true);
    var loggedIn = 0;

    authHttpClientFactory = () => AuthSaltClient(
      MockClient((request) async {
        if (request.url.path == '$apiBasePath/auth/login') {
          bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
          return http.Response(
            jsonEncode({'token': 'session', 'legacyRecovery': false}),
            200,
          );
        }
        return http.Response('{}', 200);
      }),
      legacy: true,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => loggedIn > 0
              ? const Scaffold(body: Text('signed in'))
              : LoginPage(
                  onLoginSuccess: () => setState(() => loggedIn++),
                  checkStatus: () async =>
                      const AuthStatus(setupComplete: true),
                ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'grace');
    await tester.enterText(fields.at(1), 'secret-password');
    await tester.ensureVisible(find.byKey(const ValueKey('login_submit')));
    await tester.tap(find.byKey(const ValueKey('login_submit')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('legacy_downgrade_dialog')),
      findsOneWidget,
    );
    expect(bodies, isEmpty);
    expect(loggedIn, 0);

    // Cancel keeps the form and sends nothing.
    await tester.tap(find.byKey(const ValueKey('legacy_downgrade_cancel')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('legacy_downgrade_dialog')), findsNothing);
    expect(bodies, isEmpty);
    expect(loggedIn, 0);

    // Retry and confirm sends the legacy upgrade login and signs in.
    await tester.tap(find.byKey(const ValueKey('login_submit')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('legacy_downgrade_dialog')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('legacy_downgrade_confirm')));
    await pumpWhileDeriving(tester);
    await tester.pumpAndSettle();

    expect(bodies, [
      {
        'username': 'grace',
        'password': 'secret-password',
        'authKey': expectedAuthKey,
      },
    ]);
    expect(loggedIn, 1);
    expect(find.text('signed in'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('RecoverPage prompts before sending phrase for unexpected '
      'legacyRecovery claim, cancels cleanly, and sends on confirm', (
    tester,
  ) async {
    setViewport(tester, const Size(1280, 900));
    await settings.recordKeyedAccount('grace', recovery: true);
    var finished = 0;

    authHttpClientFactory = () => AuthSaltClient(
      MockClient((request) async {
        bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response(jsonEncode({'token': 'new-token'}), 200);
      }),
      legacyRecovery: true,
    );

    await tester.pumpWidget(
      MaterialApp(home: RecoverPage(onRecoverSuccess: () => finished++)),
    );
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'grace');
    await tester.enterText(fields.at(1), 'old-quark-phrase');
    await tester.enterText(fields.at(2), 'brand-new-password');
    await tester.enterText(fields.at(3), 'brand-new-password');
    await tester.ensureVisible(find.text('Reset password'));
    await tester.tap(find.text('Reset password'));
    await pumpWhileDeriving(tester);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('legacy_downgrade_dialog')),
      findsOneWidget,
    );
    expect(bodies, isEmpty);
    expect(finished, 0);

    // Cancel keeps the user on the form without sending any recovery request.
    await tester.tap(find.byKey(const ValueKey('legacy_downgrade_cancel')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('legacy_downgrade_dialog')), findsNothing);
    expect(bodies, isEmpty);
    expect(finished, 0);

    // Retry and confirm completes legacy recovery and shows the new phrase.
    await tester.ensureVisible(find.text('Reset password'));
    await tester.tap(find.text('Reset password'));
    await pumpWhileDeriving(tester);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('legacy_downgrade_dialog')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('legacy_downgrade_confirm')));
    await pumpWhileDeriving(tester);
    await tester.pumpAndSettle();

    expect(bodies.single['recoveryPhrase'], 'old-quark-phrase');
    expect(bodies.single, contains('newRecoveryKey'));
    final step = tester.widget<RecoveryPhraseStep>(
      find.byType(RecoveryPhraseStep),
    );
    expect(step.phrase.split('-'), hasLength(16));
    expect(tester.takeException(), isNull);
  });
}
