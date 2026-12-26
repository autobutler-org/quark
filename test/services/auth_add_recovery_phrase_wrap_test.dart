import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/models/account_keys.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/models/vault_key.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/vault_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart' show VaultEntryDraft;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/auth_salt.dart';
import '../support/fake_vault.dart';
import '../support/secure_storage.dart';

/// #3530: accounts whose chat identity or vault key was created without a
/// recovery-phrase wrap can confirm their password and recovery phrase via
/// `PUT /api/v1/auth/recovery-key` (`currentRecoveryKey`), keep both across
/// account recovery without rotating the phrase, and never leak secrets to the
/// Quark.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const password = 'old-login-password';
  const newPassword = 'recovered-login-password';
  const phrase = 'apple-bread-cloud-delta-eagle-flame-grape-house';

  final settings = AppSettings.instance;
  final keystore = <String, String>{};
  late AccountCrypto accountCrypto;
  late ChatCrypto chatCrypto;
  late ChatKeysController chatKeys;
  late FakeVault vaultServer;
  WrappedChatKeys? storedChatKeys;
  late String expectedRecoveryKey;
  late String expectedAuthKey;
  late List<http.Request> putRequests;

  setUpAll(() async {
    mockSecureStorage();
    accountCrypto = await AccountCrypto.load();
    chatCrypto = await ChatCrypto.load();
    expectedRecoveryKey = await testRecoveryKey(phrase);
    expectedAuthKey = await testAuthKey(password);
  });

  setUp(() async {
    keystore.clear();
    storedChatKeys = null;
    putRequests = <http.Request>[];
    vaultServer = FakeVault()..loginAuthKey = expectedAuthKey;

    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'One', 'hostAddress': 'http://one.local'},
      ]),
      'activeHostIndex': 0,
    });
    await settings.load();
    await settings.setSessionToken('session-token');
    await settings.setUsername('grace');

    chatKeys = ChatKeysController(
      loadCrypto: () async => chatCrypto,
      fetchMine: ({sessionToken}) async => storedChatKeys,
      putMine: (keys, {sessionToken}) async => storedChatKeys = keys,
      fetchForRecovery:
          ({required username, recoveryPhrase, recoveryKey}) async {
            if (recoveryKey != expectedRecoveryKey) {
              throw const MessageException('invalid recovery phrase');
            }
            return storedChatKeys;
          },
      readCache: (key) async => keystore[key],
      writeCache: (key, value) async => keystore[key] = value,
      deleteCache: (key) async => keystore.remove(key),
      persist: true,
      kdfParams: KdfParams.standard,
    );

    chatKeysForRecoveryPhraseWrap = chatKeys.keysForRecoveryPhraseWrap;
    chatKeysForRecovery = chatKeys.keysForRecovery;
    chatKeysOnSignIn =
        ({required password, phraseWrapKey, required sessionToken, authSalt}) =>
            chatKeys.signedIn(
              password: password,
              phraseWrapKey: phraseWrapKey,
              sessionToken: sessionToken,
              authSalt: authSalt,
            );
    vaultKeyFetch = ({sessionToken}) => vaultServer.fetchKey();
    recoveryVaultKeyFetch =
        ({required username, recoveryPhrase, recoveryKey}) async {
          if (recoveryKey != expectedRecoveryKey) {
            throw const MessageException('invalid recovery phrase');
          }
          return vaultServer.key;
        };

    final inner = MockClient((request) async {
      if (request.url.path == '$apiBasePath/auth/recovery-key' &&
          request.method == 'PUT') {
        putRequests.add(request);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['password'] != expectedAuthKey) {
          return http.Response(
            jsonEncode({'error': 'incorrect password'}),
            403,
          );
        }
        if (body['currentRecoveryKey'] != expectedRecoveryKey) {
          return http.Response(
            jsonEncode({'error': 'invalid recovery phrase'}),
            403,
          );
        }
        if (body['chatKeys'] != null) {
          storedChatKeys = WrappedChatKeys.fromJson(
            body['chatKeys'] as Map<String, dynamic>,
          );
        }
        if (body['vaultKey'] != null) {
          vaultServer.key = WrappedVaultKey.fromJson(
            body['vaultKey'] as Map<String, dynamic>,
          );
        }
        return http.Response('', 204);
      }
      if (request.url.path == '$apiBasePath/auth/recover' &&
          request.method == 'POST') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['recoveryKey'] != expectedRecoveryKey) {
          return http.Response(
            jsonEncode({'error': 'invalid recovery phrase'}),
            400,
          );
        }
        if (body['chatKeys'] != null) {
          storedChatKeys = WrappedChatKeys.fromJson(
            body['chatKeys'] as Map<String, dynamic>,
          );
        }
        if (body['vaultKey'] != null) {
          vaultServer.key = WrappedVaultKey.fromJson(
            body['vaultKey'] as Map<String, dynamic>,
          );
        }
        return http.Response(jsonEncode({'token': 'recovered-token'}), 200);
      }
      return http.Response('{}', 404);
    });
    authHttpClientFactory = () => AuthSaltClient(inner);
  });

  tearDown(() async {
    await settings.setSessionToken(null);
    authHttpClientFactory = () => sharedHttpClient;
    chatKeysForRecoveryPhraseWrap =
        ChatKeysController.instance.keysForRecoveryPhraseWrap;
    chatKeysForRecovery = ChatKeysController.instance.keysForRecovery;
    chatKeysOnSignIn =
        ({required password, phraseWrapKey, required sessionToken, authSalt}) =>
            ChatKeysController.instance.signedIn(
              password: password,
              phraseWrapKey: phraseWrapKey,
              sessionToken: sessionToken,
              authSalt: authSalt,
            );
    vaultKeyFetch = VaultService.fetchKey;
    recoveryVaultKeyFetch = AuthService.fetchRecoveryVaultKey;
  });

  test(
    'refuses wrong phrase or password, then adds phrase wraps without '
    'leaking secrets and preserves chat identity + vault across recovery',
    () async {
      // 1. Both chat identity and vault are set up without a phrase wrap.
      await chatKeys.signedIn(password: password, authSalt: testAuthSalt);
      final originalBoxKey = storedChatKeys!.publicKeys.boxPublicKey;
      expect(storedChatKeys!.byPhrase, isNull);
      expect(chatKeys.needsRecoveryPhraseWrap, isTrue);

      final vault = vaultServer.controller(
        accountCrypto,
        kdfParams: KdfParams.standard,
        authSalt: () async => testAuthSalt,
      );
      addTearDown(vault.dispose);
      await vault.load();
      await vault.setUp(password);
      await vault.saveDraft(
        const VaultEntryDraft(name: 'SSH', password: 'secret-value'),
      );
      expect(vault.needsRecoveryPhraseWrap, isTrue);
      expect(vaultServer.key!.byPhrase, isNull);

      // 2. Wrong recovery phrase is refused by the Quark before anything changes.
      await expectLater(
        AuthService.addRecoveryPhraseWrap(
          password: password,
          recoveryPhrase: 'wrong-words-altogether',
        ),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.wrongRecoveryPhrase,
          ),
        ),
      );
      expect(storedChatKeys!.byPhrase, isNull);
      expect(vaultServer.key!.byPhrase, isNull);
      expect(chatKeys.needsRecoveryPhraseWrap, isTrue);

      // 3. Wrong password fails client-side before sending the request.
      final requestsBeforeWrongPw = putRequests.length;
      await expectLater(
        AuthService.addRecoveryPhraseWrap(
          password: 'wrong-password',
          recoveryPhrase: phrase,
        ),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.wrongCurrentPassword,
          ),
        ),
      );
      expect(putRequests, hasLength(requestsBeforeWrongPw));

      // 4. Right password + phrase verifies currentRecoveryKey and adds wraps.
      await AuthService.addRecoveryPhraseWrap(
        password: password,
        recoveryPhrase: '  Apple-Bread-Cloud-Delta-Eagle-Flame-Grape-House ',
      );

      final put = putRequests.last;
      final sentBody = jsonDecode(put.body) as Map<String, dynamic>;
      expect(sentBody['password'], expectedAuthKey);
      expect(sentBody['currentRecoveryKey'], expectedRecoveryKey);
      expect(sentBody.containsKey('recoveryKey'), isFalse);
      expect(sentBody.containsKey('chatKeys'), isTrue);
      expect(sentBody.containsKey('vaultKey'), isTrue);
      // Raw secrets and wrap keys must never leave the client.
      final recoveryDerived = chatCrypto.deriveRecoveryKeys(
        phrase,
        testAuthSalt,
        KdfParams.standard,
      );
      addTearDown(recoveryDerived.dispose);
      for (final forbidden in [
        password,
        phrase,
        'apple-bread-cloud',
        base64Encode(recoveryDerived.wrapKey.extractBytes()),
        base64Encode(recoveryDerived.vaultWrapKey.extractBytes()),
      ]) {
        expect(put.body, isNot(contains(forbidden)));
      }
      expect(storedChatKeys!.byPhrase, isNotNull);
      expect(vaultServer.key!.byPhrase, isNotNull);

      // 5. Account recovery with the phrase carries both chat identity and vault
      // over to the new password.
      vault.lock();
      final result = await AuthService.recover(
        username: 'grace',
        recoveryPhrase: phrase,
        newPassword: newPassword,
      );
      expect(result.vaultNotRecovered, isFalse);

      final afterChat = ChatKeysController(
        loadCrypto: () async => chatCrypto,
        fetchMine: ({sessionToken}) async => storedChatKeys,
        putMine: (keys, {sessionToken}) async => storedChatKeys = keys,
        persist: false,
        kdfParams: KdfParams.standard,
      );
      await afterChat.signedIn(password: newPassword, authSalt: testAuthSalt);
      expect(afterChat.identity!.box.publicKey, originalBoxKey);
      expect(afterChat.needsRecoveryPhraseWrap, isFalse);

      final afterVault = vaultServer.controller(
        accountCrypto,
        kdfParams: KdfParams.standard,
        authSalt: () async => testAuthSalt,
      );
      addTearDown(afterVault.dispose);
      await afterVault.load();
      await afterVault.unlock(newPassword);
      expect(afterVault.formError, isNull);
      expect(afterVault.entries.single.data.password, 'secret-value');
      expect(afterVault.needsRecoveryPhraseWrap, isFalse);
    },
  );
}
