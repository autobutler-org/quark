import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/models/account_keys.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/models/vault_key.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/invitations_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/session_key_cache.dart';
import 'package:quark_widgets/quark_widgets.dart' show VaultEntryDraft;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/auth_salt.dart';
import '../support/fake_vault.dart';
import '../support/secure_storage.dart';

const _password = 'correct horse battery staple';

class _CountingAccountCrypto extends AccountCrypto {
  _CountingAccountCrypto(super.sodium);

  int authDerivations = 0;
  int recoveryDerivations = 0;

  @override
  AuthKeys deriveAuthKeys(String password, Uint8List salt, KdfParams params) {
    authDerivations++;
    return super.deriveAuthKeys(password, salt, params);
  }

  @override
  AuthKeys deriveRecoveryKeys(String phrase, Uint8List salt, KdfParams params) {
    recoveryDerivations++;
    return super.deriveRecoveryKeys(phrase, salt, params);
  }
}

class _CountingChatCrypto extends ChatCrypto {
  _CountingChatCrypto(super.sodium, this.countingAccount);

  final _CountingAccountCrypto countingAccount;

  @override
  AccountCrypto get account => countingAccount;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final settings = AppSettings.instance;
  final secureStore = <String, String>{};
  late _CountingAccountCrypto accountCrypto;
  late _CountingChatCrypto chatCrypto;
  late FakeVault vaultServer;
  WrappedChatKeys? storedChatKeys;
  late bool legacyRecovery;
  late int vaultForbiddenStatus;
  late int chatForbiddenStatus;
  late String? expectedAuthKey;
  late String? expectedRecoveryKey;
  final requests = <http.Request>[];

  late ChatKeysController chatKeys;
  late VaultController vault;

  ChatKeysController makeChatKeys() {
    final c = ChatKeysController(
      loadCrypto: () async => chatCrypto,
      fetchMine: ({sessionToken}) async {
        if (chatForbiddenStatus != 0) throw ApiException(chatForbiddenStatus);
        return storedChatKeys;
      },
      putMine: (keys, {sessionToken}) async {
        if (chatForbiddenStatus != 0) throw ApiException(chatForbiddenStatus);
        storedChatKeys = keys;
      },
      fetchForRecovery:
          ({required username, recoveryPhrase, recoveryKey}) async {
            if (expectedRecoveryKey != null &&
                recoveryKey != expectedRecoveryKey) {
              throw const MessageException('invalid recovery phrase');
            }
            return storedChatKeys;
          },
      forgetSearch: (_) async {},
      kdfParams: KdfParams.standard,
    );
    addTearDown(c.dispose);
    return c;
  }

  VaultController makeVault() {
    final c = VaultController(
      loadCrypto: () async => accountCrypto,
      fetchKeyForSession: ({sessionToken}) async {
        if (vaultForbiddenStatus != 0) throw ApiException(vaultForbiddenStatus);
        return vaultServer.fetchKey();
      },
      putKeyForSession: (key, authKey, {recoveryKey, sessionToken}) async {
        if (vaultForbiddenStatus != 0) throw ApiException(vaultForbiddenStatus);
        return vaultServer.putKey(key, authKey, recoveryKey: recoveryKey);
      },
      deleteVault: vaultServer.deleteVault,
      replaceVaultKey: vaultServer.rewrapKey,
      listItems: vaultServer.listItems,
      createItem: vaultServer.createItem,
      updateItem: vaultServer.updateItem,
      deleteItem: vaultServer.deleteItem,
      fetchState: vaultServer.fetchState,
      commit: vaultServer.commit,
      authSalt: () async => testAuthSalt,
      session: settings.sessionTokenNotifier,
      host: settings.activeHostNotifier,
      kdfParams: KdfParams.standard,
    );
    addTearDown(c.dispose);
    return c;
  }

  setUpAll(() async {
    final sodium = (await AccountCrypto.load()).sodium;
    accountCrypto = _CountingAccountCrypto(sodium);
    chatCrypto = _CountingChatCrypto(sodium, accountCrypto);
  });

  setUp(() async {
    secureStore.clear();
    mockSecureStorage(secureStore);
    storedChatKeys = null;
    legacyRecovery = false;
    vaultForbiddenStatus = 0;
    chatForbiddenStatus = 0;
    expectedAuthKey = null;
    expectedRecoveryKey = null;
    requests.clear();
    accountCrypto.authDerivations = 0;
    accountCrypto.recoveryDerivations = 0;
    vaultServer = FakeVault();

    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'Home', 'hostAddress': 'http://one.local'},
      ]),
      'activeHostIndex': 0,
    });
    await settings.load();

    chatKeys = makeChatKeys();
    await chatKeys.start();
    vault = makeVault();
    await vault.start();

    bindAuthKeyControllersForTest(
      chatKeys: chatKeys,
      vault: vault,
      loadAccountCrypto: () async => accountCrypto,
      loadChatCrypto: () async => chatCrypto,
    );
    recoveryVaultKeyFetch =
        ({required username, recoveryPhrase, recoveryKey}) async {
          if (expectedRecoveryKey != null &&
              recoveryKey != expectedRecoveryKey) {
            throw const MessageException('invalid recovery phrase');
          }
          return vaultServer.key;
        };

    final mockClient = MockClient((request) async {
      requests.add(request);
      final path = request.url.path;
      if (path == '$apiBasePath/identity') {
        return http.Response('{"error":"not found"}', 404);
      }
      if (path == '$apiBasePath/auth/salt') {
        return http.Response(
          jsonEncode({
            'salt': base64Encode(testAuthSalt),
            'legacy': false,
            'legacyRecovery': legacyRecovery,
          }),
          200,
        );
      }
      final body = request.body.isEmpty
          ? const <String, dynamic>{}
          : jsonDecode(request.body) as Map<String, dynamic>;
      switch (path) {
        case '$apiBasePath/auth/setup':
          expectedAuthKey = body['authKey'] as String?;
          expectedRecoveryKey = body['recoveryKey'] as String?;
          vaultServer
            ..loginAuthKey = expectedAuthKey
            ..expectedRecoveryKey = expectedRecoveryKey;
          return http.Response(jsonEncode({'token': 'setup-token'}), 200);
        case '$apiBasePath/auth/invitations/accept':
          expectedAuthKey = body['authKey'] as String?;
          expectedRecoveryKey = body['recoveryKey'] as String?;
          vaultServer
            ..loginAuthKey = expectedAuthKey
            ..expectedRecoveryKey = expectedRecoveryKey;
          return http.Response(
            jsonEncode({
              'token': 'invite-token',
              'username': 'maya',
              'apps': ['files', 'photos', 'chat', 'vault'],
            }),
            200,
          );
        case '$apiBasePath/auth/login':
          if (expectedAuthKey != null && body['authKey'] != expectedAuthKey) {
            return http.Response('{"error":"invalid credentials"}', 401);
          }
          return http.Response(
            jsonEncode({
              'token': 'login-token',
              'legacyRecovery': legacyRecovery,
            }),
            200,
          );
        case '$apiBasePath/auth/recovery-key':
          if (expectedAuthKey != null && body['password'] != expectedAuthKey) {
            return http.Response('{"error":"incorrect password"}', 403);
          }
          expectedRecoveryKey =
              (body['recoveryKey'] as String?) ?? expectedRecoveryKey;
          vaultServer.expectedRecoveryKey = expectedRecoveryKey;
          if (body['chatKeys'] case final Map<String, dynamic> ck) {
            storedChatKeys = WrappedChatKeys.fromJson(ck);
          }
          if (body['vaultKey'] case final Map<String, dynamic> vk) {
            vaultServer.key = WrappedVaultKey.fromJson(vk);
          }
          legacyRecovery = false;
          return http.Response('', 204);
        case '$apiBasePath/auth/recover':
          expectedAuthKey = body['newAuthKey'] as String?;
          vaultServer.loginAuthKey = expectedAuthKey;
          if (body['newRecoveryKey'] case final String nrk) {
            expectedRecoveryKey = nrk;
            vaultServer.expectedRecoveryKey = nrk;
          }
          if (body['chatKeys'] case final Map<String, dynamic> ck) {
            storedChatKeys = WrappedChatKeys.fromJson(ck);
          }
          if (body['vaultKey'] case final Map<String, dynamic> vk) {
            vaultServer.key = WrappedVaultKey.fromJson(vk);
          }
          return http.Response(jsonEncode({'token': 'recover-token'}), 200);
        case '$apiBasePath/auth/status':
          return http.Response(
            jsonEncode({'setup': true, 'username': settings.username ?? 'ada'}),
            200,
          );
        case '$apiBasePath/auth/logout':
          return http.Response('', 204);
        default:
          return http.Response('{}', 404);
      }
    });
    authHttpClientFactory = () => mockClient;
    sharedHttpClientFactory = () => mockClient;
    resetSharedHttpClient();
  });

  tearDown(() async {
    resetAuthKeyControllersForTest();
    recoveryVaultKeyFetch = AuthService.fetchRecoveryVaultKey;
    authHttpClientFactory = () => sharedHttpClient;
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    resetSharedHttpClient();
  });

  test(
    'AuthService.setup derives password keys once, provisions both Chat and '
    'Vault with recovery-phrase wraps, and caches both across restarts',
    () async {
      final result = await AuthService.setup(
        username: 'ada',
        password: _password,
      );

      // Exactly one Argon2id derivation for the password across auth, chat, and vault.
      expect(accountCrypto.authDerivations, 1);
      expect(chatKeys.isUnlocked, isTrue);
      expect(chatKeys.needsRecoveryPhraseWrap, isFalse);
      expect(vault.status, VaultStatus.unlocked);
      expect(vault.needsRecoveryPhraseWrap, isFalse);
      expect(storedChatKeys?.byPhrase, isNotNull);
      expect(vaultServer.key?.byPhrase, isNotNull);

      // Save an item without any extra password prompt.
      await vault.saveDraft(
        const VaultEntryDraft(name: 'Router', password: 'router-password'),
      );

      // Never sent plaintext password, phrase, or vault key.
      for (final req in requests) {
        expect(req.body, isNot(contains(_password)));
        expect(req.body, isNot(contains(result.recoveryPhrase)));
        expect(req.body, isNot(contains('router-password')));
      }

      // Fresh controllers on app restart restore both Chat and Vault automatically.
      final restartedChat = makeChatKeys();
      await restartedChat.start();
      final restartedVault = makeVault();
      await restartedVault.start();
      await restartedVault.load();

      expect(restartedChat.isUnlocked, isTrue);
      expect(restartedVault.status, VaultStatus.unlocked);
      expect(restartedVault.entries.single.data.password, 'router-password');
    },
  );

  test(
    'AuthService.login derives password keys once, provisions missing vault, '
    'and unlocks both Chat and Vault before returning',
    () async {
      expectedAuthKey = await testAuthKey(_password);
      vaultServer.loginAuthKey = expectedAuthKey;
      accountCrypto.authDerivations = 0;

      await AuthService.login(username: 'ada', password: _password);

      expect(accountCrypto.authDerivations, 1);
      expect(chatKeys.isUnlocked, isTrue);
      expect(vault.status, VaultStatus.unlocked);
      expect(vaultServer.key, isNotNull);
      expect(
        await readSessionKeyCache(chatSessionCacheKey('http://one.local')),
        isNotNull,
      );
      expect(
        await readSessionKeyCache(vaultSessionCacheKey('http://one.local')),
        isNotNull,
      );
    },
  );

  test(
    'AuthService.login with legacyRecovery rotates phrase once and wraps '
    'both Chat and Vault under the new phrase across acceptSession',
    () async {
      expectedAuthKey = await testAuthKey(_password);
      vaultServer.loginAuthKey = expectedAuthKey;
      legacyRecovery = true;
      accountCrypto.authDerivations = 0;

      final result = await AuthService.login(
        username: 'ada',
        password: _password,
      );
      expect(result.recoveryPhrase, isNotNull);
      expect(accountCrypto.authDerivations, 1);

      await AuthService.acceptSession(result);

      expect(chatKeys.isUnlocked, isTrue);
      expect(chatKeys.needsRecoveryPhraseWrap, isFalse);
      expect(vault.status, VaultStatus.unlocked);
      expect(vault.needsRecoveryPhraseWrap, isFalse);
      expect(vaultServer.key?.byPhrase, isNotNull);
    },
  );

  test('InvitationsService.accept provisions and caches both Chat and Vault '
      'with phrase wraps and survives acceptSession', () async {
    accountCrypto.authDerivations = 0;

    final accepted = await InvitationsService.accept(
      code: 'invite-123',
      username: 'maya',
      password: _password,
    );
    expect(accountCrypto.authDerivations, 1);
    expect(chatKeys.isUnlocked, isTrue);
    expect(vault.status, VaultStatus.unlocked);

    await AuthService.acceptSession(
      LoginResult(
        sessionToken: accepted.sessionToken,
        username: accepted.username,
      ),
    );
    await vault.load();

    expect(chatKeys.isUnlocked, isTrue);
    expect(chatKeys.needsRecoveryPhraseWrap, isFalse);
    expect(vault.status, VaultStatus.unlocked);
    expect(vault.needsRecoveryPhraseWrap, isFalse);
  });

  test('AuthService.recover re-wraps and unlocks both Chat and Vault without '
      'extra password prompts', () async {
    final setup = await AuthService.setup(username: 'ada', password: _password);
    await vault.saveDraft(
      const VaultEntryDraft(name: 'Email', password: 'mail-secret'),
    );
    await AuthService.logout();
    expect(chatKeys.isUnlocked, isFalse);
    expect(vault.status, isNot(VaultStatus.unlocked));

    const newPassword = 'brand-new-quark-password';
    accountCrypto.authDerivations = 0;
    final recovered = await AuthService.recover(
      username: 'ada',
      recoveryPhrase: setup.recoveryPhrase,
      newPassword: newPassword,
    );

    expect(recovered.vaultNotRecovered, isFalse);
    expect(accountCrypto.authDerivations, 1);
    expect(chatKeys.isUnlocked, isTrue);
    await vault.load();
    expect(vault.status, VaultStatus.unlocked);
    expect(vault.entries.single.data.password, 'mail-secret');
  });

  test('pre-existing session with cleared key cache re-authenticates once to '
      'unlock both Chat and Vault, rejecting wrong passwords', () async {
    await AuthService.setup(username: 'ada', password: _password);
    await vault.saveDraft(
      const VaultEntryDraft(name: 'NAS', password: 'nas-password'),
    );

    // Simulate local key cache cleared while session token remains valid.
    await forgetSessionKeysForHost('http://one.local');
    final upgradedChat = makeChatKeys();
    await upgradedChat.start();
    final upgradedVault = makeVault();
    await upgradedVault.start();
    await upgradedVault.load();
    bindAuthKeyControllersForTest(
      chatKeys: upgradedChat,
      vault: upgradedVault,
      loadAccountCrypto: () async => accountCrypto,
      loadChatCrypto: () async => chatCrypto,
    );

    expect(upgradedChat.isUnlocked, isFalse);
    expect(upgradedVault.status, VaultStatus.locked);

    // Wrong password fails cleanly and unlocks neither.
    await expectLater(
      AuthService.unlockSessionKeys('wrong-password'),
      throwsA(isA<MessageException>()),
    );
    expect(upgradedChat.isUnlocked, isFalse);
    expect(upgradedVault.status, VaultStatus.locked);

    // Right password derives once and unlocks + caches BOTH Chat and Vault.
    accountCrypto.authDerivations = 0;
    await AuthService.unlockSessionKeys(_password);

    expect(accountCrypto.authDerivations, 1);
    expect(upgradedChat.isUnlocked, isTrue);
    expect(upgradedVault.status, VaultStatus.unlocked);
    expect(upgradedVault.entries.single.data.password, 'nas-password');
  });

  test('sign-out and 401 session expiration immediately delete cached Chat and '
      'Vault keys', () async {
    await AuthService.setup(username: 'ada', password: _password);
    expect(
      await readSessionKeyCache(chatSessionCacheKey('http://one.local')),
      isNotNull,
    );
    expect(
      await readSessionKeyCache(vaultSessionCacheKey('http://one.local')),
      isNotNull,
    );

    await AuthService.logout();

    expect(chatKeys.isUnlocked, isFalse);
    expect(vault.status, isNot(VaultStatus.unlocked));
    expect(
      await readSessionKeyCache(chatSessionCacheKey('http://one.local')),
      isNull,
    );
    expect(
      await readSessionKeyCache(vaultSessionCacheKey('http://one.local')),
      isNull,
    );

    // Sign back in, then simulate a 401 clearing the session token.
    await AuthService.login(username: 'ada', password: _password);
    expect(chatKeys.isUnlocked, isTrue);
    expect(vault.status, VaultStatus.unlocked);

    await settings.setSessionToken(null);
    await pumpEventQueue();

    expect(chatKeys.isUnlocked, isFalse);
    expect(vault.status, isNot(VaultStatus.unlocked));
    expect(
      await readSessionKeyCache(chatSessionCacheKey('http://one.local')),
      isNull,
    );
    expect(
      await readSessionKeyCache(vaultSessionCacheKey('http://one.local')),
      isNull,
    );
  });

  test(
    'login still succeeds when account lacks Chat or Vault app grants (403)',
    () async {
      expectedAuthKey = await testAuthKey(_password);
      vaultForbiddenStatus = 403;
      chatForbiddenStatus = 403;

      final result = await AuthService.login(
        username: 'ada',
        password: _password,
      );

      expect(result.sessionToken, 'login-token');
      expect(settings.sessionToken, 'login-token');
    },
  );
}
