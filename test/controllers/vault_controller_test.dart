// cspell:ignore rewrap
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/models/account_keys.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/vault_autofill_app_links.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/vault_export.dart';
import 'package:quark_widgets/quark_widgets.dart' show VaultEntryDraft;

import '../support/fake_vault.dart';

const _password = 'correct horse battery staple';

void main() {
  late AccountCrypto crypto;
  late FakeVault server;
  late StreamController<FileEvent> events;
  late ValueNotifier<String?> session;

  setUpAll(() async => crypto = await AccountCrypto.load());

  setUp(() {
    server = FakeVault();
    events = StreamController<FileEvent>.broadcast();
    session = ValueNotifier('token');
  });

  tearDown(() => events.close());

  VaultController controller({
    Future<String?> Function(String key)? readCache,
    Future<void> Function(String key, String value)? writeCache,
    Future<void> Function(String key)? deleteCache,
    bool persist = false,
  }) {
    final c = server.controller(
      crypto,
      events: events.stream,
      session: session,
      readCache: readCache,
      writeCache: writeCache,
      deleteCache: deleteCache,
      persist: persist,
    );
    addTearDown(c.dispose);
    return c;
  }

  /// A controller with a vault set up under [_password] and unlocked.
  Future<VaultController> unlocked() async {
    final c = controller();
    await c.load();
    await c.setUp(_password);
    expect(c.status, VaultStatus.unlocked);
    return c;
  }

  const github = VaultItemData(
    kind: VaultItemKind.entry,
    name: 'GitHub',
    url: 'https://github.com/login',
    username: 'grace',
    password: 'gh-secret-password',
  );

  test('loads to no vault, then to locked once one exists', () async {
    final c = controller();
    expect(c.status, VaultStatus.loading);

    await c.load();
    expect(c.status, VaultStatus.noVault);

    await (await unlocked()).load();
    await c.load();
    expect(c.status, VaultStatus.locked);
  });

  test('a failed load is an error, and the next one clears it', () async {
    var fail = true;
    final c = VaultController(
      loadCrypto: () async => crypto,
      fetchKey: () async =>
          fail ? throw const ApiException(500) : server.fetchKey(),
      authSalt: () async => fakeVaultSalt,
      events: events.stream,
    );
    addTearDown(c.dispose);

    await c.load();
    expect(c.status, VaultStatus.error);
    expect(c.error, isA<ApiException>());

    fail = false;
    await c.load();
    expect(c.status, VaultStatus.noVault);
  });

  group('setting up with the recovery phrase', () {
    const phrase = 'Apple-Bread-Cloud-Delta';

    test('adds a phrase wrap that opens to the same key, and sends only '
        'wraps', () async {
      final c = controller();
      await c.load();

      await c.setUp(_password, phrase: phrase);

      expect(c.status, VaultStatus.unlocked);
      final stored = server.key!;
      expect(stored.kdfParams.alg, KdfParams.phraseSplitAlgorithm);
      expect(stored.byPhrase!.salt, fakeVaultSalt);
      final byPassword = crypto.deriveAuthKeys(
        _password,
        fakeVaultSalt,
        stored.kdfParams,
      );
      // Normalized, as a recovery types it.
      final byPhrase = crypto.deriveRecoveryKeys(
        'apple-bread-cloud-delta',
        fakeVaultSalt,
        stored.kdfParams,
      );
      addTearDown(byPassword.dispose);
      addTearDown(byPhrase.dispose);
      final one = crypto.unwrapVaultKey(
        stored.byPassword,
        byPassword.vaultWrapKey,
        wrongSecret: 'x',
      );
      final two = crypto.unwrapVaultKey(
        stored.byPhrase!,
        byPhrase.vaultWrapKey,
        wrongSecret: 'x',
      );
      addTearDown(one.dispose);
      addTearDown(two.dispose);
      expect(two.extractBytes(), one.extractBytes());
      final sent = server.sent.single;
      final sentJson = jsonDecode(sent) as Map<String, dynamic>;
      expect(sentJson.keys, {
        'wrappedByPassword',
        'saltPw',
        'wrappedByPhrase',
        'saltRp',
        'kdfParams',
        'password',
        'recoveryKey',
      });
      expect(sentJson['recoveryKey'], byPhrase.authKey);
      for (final secret in [
        _password,
        phrase,
        'apple-bread',
        base64Encode(one.extractBytes()),
        base64Encode(byPhrase.vaultWrapKey.extractBytes()),
        base64Encode(byPhrase.wrapKey.extractBytes()),
      ]) {
        expect(sent, isNot(contains(secret)));
      }
    });

    test('a blank phrase leaves the phrase wrap out', () async {
      final c = controller();
      await c.load();

      await c.setUp(_password, phrase: '   ');

      expect(server.key!.byPhrase, isNull);
      expect(server.key!.kdfParams.alg, KdfParams.splitAlgorithm);
    });
  });

  group('folders', () {
    test('a blank name is refused and nothing is stored', () async {
      final c = await unlocked();

      await expectLater(
        c.createFolder('  '),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.nameBlank,
          ),
        ),
      );
      expect(server.items, isEmpty);
    });

    test('are made encrypted, and deleting one leaves its entries '
        'in no folder', () async {
      final c = await unlocked();

      final work = await c.createFolder('  Work ');
      expect(c.folderOptions.single.name, 'Work');
      expect(server.sent.last, isNot(contains('Work')));
      final id = await c.saveDraft(
        VaultEntryDraft(name: 'GitHub', password: 'p', folderId: work),
      );
      c.filterFolder(work);

      await c.delete(work);

      expect(c.folders, isEmpty);
      expect(c.folderId, isNull);
      expect(c.folderNameOf(c.itemById(id)!.data.folderId), '');
      expect(c.visibleEntries.single.id, id);
      expect(server.items.keys, [id]);
    });
  });

  group('setting up', () {
    test('wraps a new key under the login password, with no phrase wrap, and '
        'never sends the key', () async {
      final c = await unlocked();

      final stored = server.key!;
      expect(stored.byPhrase, isNull);
      expect(stored.byPassword.salt, fakeVaultSalt);
      expect(stored.kdfParams.alg, KdfParams.splitAlgorithm);
      final keys = crypto.deriveAuthKeys(_password, fakeVaultSalt, cheapKdf);
      addTearDown(keys.dispose);
      final opened = crypto.unwrapVaultKey(
        stored.byPassword,
        keys.vaultWrapKey,
        wrongSecret: 'x',
      );
      addTearDown(opened.dispose);
      expect(opened.extractBytes(), hasLength(32));
      expect(c.entries, isEmpty);
      for (final body in server.sent) {
        expect(body, isNot(contains(_password)));
        expect(body, isNot(contains(base64Encode(opened.extractBytes()))));
      }
    });

    test('a password the account does not sign in with is refused, and '
        'nothing is stored', () async {
      server.loginAuthKey = fakeLoginAuthKey(crypto, _password);
      final c = controller();
      await c.load();

      await c.setUp('not the login password');

      expect(c.status, VaultStatus.noVault);
      expect(
        c.formError,
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          Errors.vaultNotLoginPassword,
        ),
      );
      expect(server.key, isNull);

      // The same form then takes the right one.
      await c.setUp(_password);
      expect(c.formError, isNull);
      expect(c.status, VaultStatus.unlocked);
    });

    test('re-confirms with the login password\'s auth key, the only key '
        'sent', () async {
      final authKey = fakeLoginAuthKey(crypto, _password);
      server.loginAuthKey = authKey;
      final c = controller();
      await c.load();

      await c.setUp(_password);

      final body = jsonDecode(server.sent.single) as Map<String, dynamic>;
      expect(body['password'], authKey);
      expect(body.keys, {
        'wrappedByPassword',
        'saltPw',
        'kdfParams',
        'password',
      });
      final keys = crypto.deriveAuthKeys(_password, fakeVaultSalt, cheapKdf);
      addTearDown(keys.dispose);
      final vaultKey = crypto.unwrapVaultKey(
        server.key!.byPassword,
        keys.vaultWrapKey,
        wrongSecret: 'x',
      );
      addTearDown(vaultKey.dispose);
      for (final secret in [
        _password,
        base64Encode(vaultKey.extractBytes()),
        base64Encode(keys.vaultWrapKey.extractBytes()),
        base64Encode(keys.wrapKey.extractBytes()),
      ]) {
        expect(server.sent.single, isNot(contains(secret)));
      }
    });

    test('too many attempts carries the 429 to the form', () async {
      final c = VaultController(
        loadCrypto: () async => crypto,
        fetchKey: server.fetchKey,
        putKey: (_, _, {recoveryKey}) => Future.error(const ApiException(429)),
        authSalt: () async => fakeVaultSalt,
        events: events.stream,
        kdfParams: cheapKdf,
      );
      addTearDown(c.dispose);
      await c.load();

      await c.setUp(_password);

      expect(c.status, VaultStatus.noVault);
      expect(
        Errors.message(c.formError, 'set up your vault'),
        'Too many requests. Wait a moment and try again.',
      );
    });

    test('a vault another session made first is unlocked instead', () async {
      final c = controller();
      await c.load();
      await (await unlocked()).load();

      await c.setUp(_password);

      expect(c.formError, isNull);
      expect(c.status, VaultStatus.locked);
    });

    test('verifies recovery phrase before storing a vault key and reports '
        'phrase-wrap status (#3530)', () async {
      final phraseKeys = crypto.deriveRecoveryKeys(
        'apple-bread-cloud',
        fakeVaultSalt,
        cheapKdf,
      );
      addTearDown(phraseKeys.dispose);
      server.expectedRecoveryKey = phraseKeys.authKey;

      final c = controller();
      await c.load();
      await c.setUp(_password, phrase: 'wrong-phrase');

      expect(c.status, VaultStatus.noVault);
      expect(
        c.formError,
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          Errors.wrongRecoveryPhrase,
        ),
      );
      expect(server.key, isNull);

      await c.setUp(_password, phrase: 'Apple-Bread-Cloud');
      expect(c.formError, isNull);
      expect(c.status, VaultStatus.unlocked);
      expect(c.missingPhraseWrap, isFalse);
      expect(c.needsRecoveryPhraseWrap, isFalse);
      final body = jsonDecode(server.sent.last) as Map<String, dynamic>;
      expect(body['recoveryKey'], phraseKeys.authKey);

      // Without a phrase, the vault unlocks with needsRecoveryPhraseWrap true.
      server = FakeVault();
      final bare = controller();
      await bare.load();
      await bare.setUp(_password);
      expect(bare.missingPhraseWrap, isTrue);
      expect(bare.needsRecoveryPhraseWrap, isTrue);
      bare.lock();
      expect(bare.missingPhraseWrap, isTrue);
      expect(bare.needsRecoveryPhraseWrap, isFalse);
    });
  });

  group('unlocking', () {
    test('with the wrong password says so and stays locked', () async {
      await unlocked();
      final c = controller();
      await c.load();

      await c.unlock('not the password');

      expect(c.status, VaultStatus.locked);
      expect(c.isBusy, isFalse);
      expect(
        c.formError,
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          Errors.vaultWrongPassword,
        ),
      );
    });

    test(
      'with the login password decrypts what another device saved',
      () async {
        final first = await unlocked();
        await first.save(github);
        final c = controller();
        await c.load();

        await c.unlock(_password);

        expect(c.status, VaultStatus.unlocked);
        expect(c.formError, isNull);
        expect(c.entries.single.data.password, 'gh-secret-password');
      },
    );

    test('leaves out an item that does not open, and keeps the rest', () async {
      final first = await unlocked();
      await first.save(github);
      server.items[99] = VaultCiphertext(
        id: 99,
        ciphertext: Uint8List(40),
        nonce: Uint8List(24),
      );
      final c = controller();
      await c.load();

      await c.unlock(_password);

      expect(c.entries.map((e) => e.data.name), ['GitHub']);
    });
  });

  group('items', () {
    test(
      'are stored only as ciphertext that opens to what was saved',
      () async {
        final c = await unlocked();

        final id = await c.save(github);

        final stored = server.items[id]!;
        expect(stored.formatVersion, 1);
        expect(server.sent.last, isNot(contains('GitHub')));
        expect(server.sent.last, isNot(contains('gh-secret-password')));
        expect(server.sent.last, isNot(contains('github.com')));
        expect(c.itemById(id)!.data.username, 'grace');
      },
    );

    test('edit, file in a folder, and delete', () async {
      final c = await unlocked();
      final folder = await c.save(const VaultItemData.folder('Work'));
      final id = await c.saveDraft(
        const VaultEntryDraft(name: 'GitHub', username: 'grace'),
      );

      await c.saveDraft(
        VaultEntryDraft(name: 'GitHub', username: 'ada', folderId: folder),
        id: id,
      );
      expect(c.entries.single.data.username, 'ada');
      expect(c.folderNameOf(c.entries.single.data.folderId), 'Work');
      expect(c.folders.single.data.name, 'Work');
      expect(c.draftOf(id).username, 'ada');

      await c.delete(id);
      expect(c.entries, isEmpty);
      expect(server.items.keys, [folder]);

      // A second device sees the same thing.
      final other = controller();
      await other.load();
      await other.unlock(_password);
      expect(other.folders.single.data.name, 'Work');
      expect(other.entries, isEmpty);
    });

    test('an edit in the app keeps the match mode another client set '
        '(#3207)', () async {
      final c = await unlocked();
      final id = await c.save(
        const VaultItemData(
          kind: VaultItemKind.entry,
          name: 'GitHub',
          url: 'https://github.com/login',
          matchMode: VaultMatchMode.startsWith,
        ),
      );

      await c.saveDraft(c.draftOf(id), id: id);

      expect(c.itemById(id)!.data.matchMode, VaultMatchMode.startsWith);
      final fresh = await c.saveDraft(const VaultEntryDraft(name: 'New'));
      expect(c.itemById(fresh)!.data.matchMode, VaultMatchMode.baseDomain);
    });

    test('search, folder filtering and URL matching run in memory', () async {
      final c = await unlocked();
      final work = await c.save(const VaultItemData.folder('Work'));
      await c.save(github);
      await c.save(
        VaultItemData(
          kind: VaultItemKind.entry,
          name: 'Mail',
          url: 'mail.example.com',
          username: 'grace@example.com',
          folderId: work,
        ),
      );
      final sentBefore = server.sent.length;

      c.search('GIT');
      expect(c.visibleRows.map((r) => r.name), ['GitHub']);
      // The muted line is the site and the username (#4234).
      expect(c.visibleRows.single.subtitle, 'github.com · grace');
      c.search('grace@');
      expect(c.visibleRows.map((r) => r.name), ['Mail']);
      c.search('');
      c.filterFolder(work);
      expect(c.visibleEntries.map((e) => e.data.name), ['Mail']);
      c.filterFolder(null);
      expect(c.visibleEntries, hasLength(2));

      expect(server.sent, hasLength(sentBefore));
    });

    test('a generated password comes from the default pool', () async {
      final c = await unlocked();

      final password = c.generate();

      expect(password, hasLength(20));
    });
  });

  group('locking', () {
    test('forgets the key and every decrypted item', () async {
      final c = await unlocked();
      await c.save(github);
      c.search('git');

      c.lock();

      expect(c.status, VaultStatus.locked);
      expect(c.entries, isEmpty);
      expect(c.query, isEmpty);
      await expectLater(
        c.save(github),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.vaultLocked,
          ),
        ),
      );
      expect(
        () => c.export(VaultExportFormat.json),
        throwsA(isA<MessageException>()),
      );
    });

    test('persists the open vault key across restarts while signed in, and '
        'wipes it on sign-out (#6119)', () async {
      final cache = <String, String>{};
      final c = controller(
        readCache: (k) async => cache[k],
        writeCache: (k, v) async => cache[k] = v,
        deleteCache: (k) async => cache.remove(k),
        persist: true,
      );
      await c.signedIn(password: _password, authSalt: fakeVaultSalt);
      await c.save(github);
      expect(c.status, VaultStatus.unlocked);
      expect(cache, isNotEmpty);

      // A fresh controller on restart restores the cached key without prompting.
      final restarted = controller(
        readCache: (k) async => cache[k],
        writeCache: (k, v) async => cache[k] = v,
        deleteCache: (k) async => cache.remove(k),
        persist: true,
      );
      await restarted.start();
      await restarted.load();
      expect(restarted.status, VaultStatus.unlocked);
      expect(restarted.entries.single.data.name, 'GitHub');

      // Signing out deletes the cached key immediately.
      session.value = null;
      await pumpEventQueue();
      expect(restarted.status, VaultStatus.loading);
      expect(cache, isEmpty);
    });

    test('happens when the session changes', () async {
      final c = await unlocked();

      session.value = null;

      expect(c.status, VaultStatus.loading);
      expect(c.entries, isEmpty);
    });
  });

  group('vault_changed', () {
    test('reads the items another session changed', () async {
      final c = await unlocked();
      final other = controller();
      await other.load();
      await other.unlock(_password);
      await other.save(github);
      expect(c.entries, isEmpty);

      events.add(
        const FileEvent(kind: 'vault_changed', path: '', data: {'itemId': 1}),
      );
      await pumpEventQueue();

      expect(c.entries.single.data.name, 'GitHub');
    });

    test('locks a vault deleted from another session', () async {
      final c = await unlocked();
      await c.save(github);

      await server.deleteVault('');
      events.add(
        const FileEvent(kind: 'vault_changed', path: '', data: {'itemId': 0}),
      );
      await pumpEventQueue();

      expect(c.status, VaultStatus.noVault);
      expect(c.entries, isEmpty);
    });
  });

  test('starting over deletes the old vault and immediately opens a fresh '
      'empty vault (#3615, #6119)', () async {
    server.loginAuthKey = fakeLoginAuthKey(crypto, _password);
    final c = await unlocked();
    await c.save(github);

    await c.startOver(_password);

    expect(c.status, VaultStatus.unlocked);
    expect(server.key, isNotNull);
    expect(server.items, isEmpty);
    expect(c.entries, isEmpty);
  });

  test('starting over with a password the account does not sign in with '
      'deletes nothing (#3615)', () async {
    server.loginAuthKey = fakeLoginAuthKey(crypto, _password);
    final c = await unlocked();
    await c.save(github);
    c.lock();

    await expectLater(
      c.startOver('not the login password'),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          Errors.incorrectPassword,
        ),
      ),
    );

    expect(c.status, VaultStatus.locked);
    expect(server.key, isNotNull);
    expect(server.items, hasLength(1));
  });

  group('import and export', () {
    test(
      'import files folders, skips duplicates, and counts the rest',
      () async {
        final c = await unlocked();
        await c.save(github);
        const csv =
            'folder,favorite,type,name,notes,fields,reprompt,login_uri,'
            'login_username,login_password,login_totp\n'
            'Social,,login,GitHub,,,0,https://github.com,grace,pw,\n'
            'Banking,,login,Bank,,,,https://bank.example,bob,bank-pw,\n'
            ',,login,,,,,,,,\n';

        final result = await c.import(csv);

        expect(result.imported, 1);
        expect(result.skipped, 1);
        expect(result.errors, hasLength(1));
        final bank = c.entries.firstWhere((e) => e.data.name == 'Bank');
        expect(c.folderNameOf(bank.data.folderId), 'Banking');
        expect(server.sent.join(), isNot(contains('bank-pw')));
      },
    );

    test('a JSON export reads back through the import', () async {
      final c = await unlocked();
      final work = await c.save(const VaultItemData.folder('Work'));
      await c.save(
        VaultItemData(
          kind: VaultItemKind.entry,
          name: 'GitHub',
          url: 'https://github.com',
          username: 'grace',
          password: 'pw',
          folderId: work,
        ),
      );
      final exported = c.export(VaultExportFormat.json);
      await c.startOver(_password);

      final result = await c.import(exported);

      expect(result.imported, 1);
      expect(c.entries.single.data.password, 'pw');
      expect(c.folderNameOf(c.entries.single.data.folderId), 'Work');
    });
  });

  group('a vault restored onto new hardware', () {
    const oldPassword = 'the password at backup time';
    const loginPassword = 'the password signed in with now';
    const phrase = 'Apple-Bread-Cloud-Delta';
    final oldSalt = Uint8List.fromList(List.generate(16, (i) => i + 1));
    final newSalt = Uint8List.fromList(List.generate(16, (i) => i + 50));

    /// A vault set up under [salt]. [useSalt] is what the next [load] reads.
    Future<
      ({VaultController controller, void Function(Uint8List salt) useSalt})
    >
    setUpUnder(Uint8List salt) async {
      var current = salt;
      final c = server.controller(
        crypto,
        authSalt: () async => current,
        events: events.stream,
      );
      addTearDown(c.dispose);
      await c.load();
      await c.setUp(oldPassword, phrase: phrase);
      return (
        controller: c,
        useSalt: (next) {
          current = next;
        },
      );
    }

    test(
      'opens with the backup password, then with the sign-in password',
      () async {
        final rig = await setUpUnder(oldSalt);
        final c = rig.controller;
        final phraseWrap = server.key!.byPhrase!;
        final phraseBytes = phraseWrap.wrapped;
        final phraseSalt = phraseWrap.salt;
        c.lock();
        rig.useSalt(newSalt);

        await c.load();
        expect(c.opensWithBackupPassword, isTrue);
        expect(c.status, VaultStatus.locked);

        final before = server.sent.length;
        await c.unlock('not the backup password', loginPassword: loginPassword);
        expect(c.status, VaultStatus.locked);
        expect(server.sent, hasLength(before));
        expect(
          c.formError,
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.vaultWrongBackupPassword,
          ),
        );

        final login = crypto.deriveAuthKeys(loginPassword, newSalt, cheapKdf);
        addTearDown(login.dispose);
        server.loginAuthKey = login.authKey;

        await c.unlock(oldPassword, loginPassword: loginPassword);

        expect(c.formError, isNull);
        expect(c.status, VaultStatus.unlocked);
        expect(server.key!.byPhrase!.wrapped, same(phraseBytes));
        expect(server.key!.byPhrase!.salt, same(phraseSalt));
        expect(listEquals(server.key!.byPassword.salt, newSalt), isTrue);
        final rewrapRaw = server.sent.lastWhere(
          (raw) => raw.contains('"newAuthKey"'),
        );
        final body = jsonDecode(rewrapRaw) as Map<String, dynamic>;
        expect(body['password'], login.authKey);
        expect(body['newAuthKey'], login.authKey);
        expect(body.containsKey('chatKeys'), isFalse);
        final opened = crypto.unwrapVaultKey(
          server.key!.byPassword,
          login.vaultWrapKey,
          wrongSecret: 'x',
        );
        addTearDown(opened.dispose);
        expect(rewrapRaw, isNot(contains(base64Encode(opened.extractBytes()))));
        expect(rewrapRaw, isNot(contains(oldPassword)));
        expect(rewrapRaw, isNot(contains(loginPassword)));

        c.lock();
        expect(c.opensWithBackupPassword, isFalse);
        await c.unlock(loginPassword);
        expect(c.status, VaultStatus.unlocked);

        c.lock();
        await c.unlock(oldPassword);
        expect(c.status, VaultStatus.locked);
        expect(
          c.formError,
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.vaultWrongPassword,
          ),
        );
      },
    );

    test(
      'a wrong sign-in password is refused and the vault stays locked',
      () async {
        final rig = await setUpUnder(oldSalt);
        final c = rig.controller;
        c.lock();
        rig.useSalt(newSalt);
        await c.load();
        final before = jsonEncode(server.key!.toJson());
        final login = crypto.deriveAuthKeys(loginPassword, newSalt, cheapKdf);
        addTearDown(login.dispose);
        server.loginAuthKey = login.authKey;

        await c.unlock(oldPassword, loginPassword: 'not the sign-in password');

        expect(c.status, VaultStatus.locked);
        expect(jsonEncode(server.key!.toJson()), before);
        expect(
          c.formError,
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.vaultRewrapWrongPassword,
          ),
        );
      },
    );
  });

  group('passkeys and ETag/If-Match (#3206)', () {
    const githubPasskey = VaultPasskey(
      rpId: 'github.com',
      rpName: 'GitHub',
      credentialId: 'cred-github-1',
      userHandle: 'user-grace-1',
      userName: 'grace',
      userDisplayName: 'Grace Hopper',
      privateKey: 'secret-pkcs8-private-key-material',
      algorithm: -7,
      signCount: 0,
      createdAt: '2026-04-01T12:00:00Z',
    );

    const bankPasskey = VaultPasskey(
      rpId: 'bank.example',
      rpName: 'Example Bank',
      credentialId: 'cred-bank-1',
      userHandle: 'user-grace-2',
      userName: 'grace@bank.example',
      privateKey: 'secret-bank-private-key-material',
      algorithm: -8,
      signCount: 0,
      createdAt: '2026-04-02T08:30:00Z',
    );

    test(
      'filters passkeys by rpId locally without sending plaintext',
      () async {
        final c = await unlocked();
        await c.save(
          const VaultItemData(
            kind: VaultItemKind.entry,
            name: 'GitHub Passkey',
            passkey: githubPasskey,
          ),
        );
        await c.save(
          const VaultItemData(
            kind: VaultItemKind.entry,
            name: 'Bank Passkey',
            passkey: bankPasskey,
          ),
        );
        await c.save(github);

        expect(c.passkeysForRpId('github.com').map((e) => e.data.name), [
          'GitHub Passkey',
        ]);
        expect(c.passkeysForRpId('gist.github.com').map((e) => e.data.name), [
          'GitHub Passkey',
        ]);
        expect(c.passkeysForRpId('other.example'), isEmpty);

        // Nothing uploaded to the server carries relying party IDs or keys.
        final wire = server.sent.join('\n');
        expect(wire, isNot(contains('github.com')));
        expect(wire, isNot(contains(githubPasskey.privateKey)));
      },
    );

    test('saveDraft preserves passkey when editing entry fields', () async {
      final c = await unlocked();
      final id = await c.save(
        const VaultItemData(
          kind: VaultItemKind.entry,
          name: 'GitHub',
          url: 'https://github.com/login',
          username: 'grace',
          password: 'old-password',
          passkey: githubPasskey,
        ),
      );

      final draft = c.draftOf(id);
      expect(draft.passkey?.rpId, 'github.com');
      expect(draft.passkey?.algorithmLabel, 'ES256');
      expect(draft.passkey?.createdAt, '2026-04-01');
      expect(draft.passkey?.synced, isTrue);

      await c.saveDraft(
        const VaultEntryDraft(
          name: 'GitHub Work',
          url: 'https://github.com/login',
          username: 'grace',
          password: 'new-password',
          notes: 'Updated notes',
        ),
        id: id,
      );

      final updated = c.itemById(id)!.data;
      expect(updated.name, 'GitHub Work');
      expect(updated.password, 'new-password');
      expect(updated.notes, 'Updated notes');
      expect(updated.passkey, githubPasskey);
    });

    test('visibleRows marks passkey entries and search matches rpId', () async {
      final c = await unlocked();
      await c.save(
        const VaultItemData(
          kind: VaultItemKind.entry,
          name: 'Example Bank',
          passkey: bankPasskey,
        ),
      );
      await c.save(github);

      final rows = c.visibleRows;
      final bankRow = rows.firstWhere((r) => r.name == 'Example Bank');
      final githubRow = rows.firstWhere((r) => r.name == 'GitHub');
      expect(bankRow.hasPasskey, isTrue);
      expect(bankRow.subtitle, 'bank.example · grace@bank.example');
      expect(githubRow.hasPasskey, isFalse);

      c.search('bank.example');
      expect(c.visibleRows.map((r) => r.name), ['Example Bank']);
    });

    test('sends cached ETag via If-Match and surfaces 412 conflicts', () async {
      final c = server.controller(
        crypto,
        events: events.stream,
        session: session,
        useAtomicCommits: false,
      );
      addTearDown(c.dispose);
      await c.load();
      await c.setUp(_password);
      final id = await c.save(
        const VaultItemData(
          kind: VaultItemKind.entry,
          name: 'GitHub',
          passkey: githubPasskey,
        ),
      );
      final initialETag = c.itemById(id)!.etag;
      expect(initialETag, isNotNull);

      await c.save(
        VaultItemData(
          kind: VaultItemKind.entry,
          name: 'GitHub',
          passkey: githubPasskey.copyWith(signCount: 1),
        ),
        id: id,
      );
      expect(server.receivedIfMatch.last, initialETag);
      final nextETag = c.itemById(id)!.etag;
      expect(nextETag, isNot(initialETag));

      // Simulate another device modifying the item concurrently on the server.
      await server.updateItem(id, server.items[id]!, ifMatch: nextETag);

      await expectLater(
        c.save(
          VaultItemData(
            kind: VaultItemKind.entry,
            name: 'GitHub',
            passkey: githubPasskey.copyWith(signCount: 2),
          ),
          id: id,
        ),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 412),
        ),
      );
      expect(
        Errors.vault(const ApiException(412), 'save the entry'),
        Errors.vaultItemChanged,
      );
    });

    test('export and import round-trip passkey entries', () async {
      final c = await unlocked();
      await c.save(
        const VaultItemData(
          kind: VaultItemKind.entry,
          name: 'GitHub',
          passkey: githubPasskey,
        ),
      );
      final jsonExport = c.export(VaultExportFormat.json);

      // Import into a fresh vault.
      final freshServer = FakeVault();
      final fresh = freshServer.controller(crypto);
      addTearDown(fresh.dispose);
      await fresh.load();
      await fresh.setUp(_password);

      final result = await fresh.import(jsonExport);
      expect(result.imported, 1);
      expect(result.errors, isEmpty);
      expect(fresh.entries.single.data.passkey, githubPasskey);
    });
  });

  group('native Android app links (#3601)', () {
    const accountKey =
        'acct_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const bankDigestHex =
        '146de983c5730650d8eeb9952f34fc6416a08342e61dbea88a0496b23fcf44e5';
    const bankDigestColon =
        '14:6D:E9:83:C5:73:06:50:D8:EE:B9:95:2F:34:FC:64:'
        '16:A0:83:42:E6:1D:BE:A8:8A:04:96:B2:3F:CF:44:E5';
    const secondDigestColon =
        'FF:FF:FF:FF:FF:FF:FF:FF:FF:FF:FF:FF:FF:FF:FF:FF:'
        'FF:FF:FF:FF:FF:FF:FF:FF:FF:FF:FF:FF:FF:FF:FF:FF';

    test('editing an entry keeps its Android app link and fields from a '
        'newer app', () async {
      final c = await unlocked();
      final id = await c.save(
        VaultItemData.fromJson({
          'kind': 'entry',
          'name': 'Bank',
          'username': 'grace',
          'androidApps': [
            {
              'packageName': 'com.example.bank',
              'sha256CertFingerprints': [bankDigestColon],
              'label': 'Example Bank',
            },
          ],
          'futureFlag': true,
        }),
      );

      await c.saveDraft(
        const VaultEntryDraft(name: 'Bank', username: 'ada'),
        id: id,
      );

      final other = controller();
      await other.load();
      await other.unlock(_password);
      final json = other.itemById(id)!.data.toJson();
      expect(json['username'], 'ada');
      expect(json['androidApps'], [
        {
          'packageName': 'com.example.bank',
          'sha256CertFingerprints': [bankDigestColon],
          'label': 'Example Bank',
        },
      ]);
      expect(json['futureFlag'], isTrue);
    });

    test(
      'linkAndroidApp and unlinkAndroidApp encrypt changes and reject package-only links',
      () async {
        final fakeLinks = _MemoryAppLinksStore();
        final c = server.controller(
          crypto,
          events: events.stream,
          session: session,
          autofillAppLinksStore: fakeLinks,
          accountKey: () => accountKey,
        );
        addTearDown(c.dispose);
        await c.load();
        await c.setUp(_password);

        final id = await c.save(
          const VaultItemData(
            kind: VaultItemKind.entry,
            name: 'Example Bank',
            url: 'https://bank.example',
            username: 'grace',
            password: 'bank-password',
          ),
        );

        // Rejects package-only or malformed fingerprints.
        await expectLater(
          c.linkAndroidApp(
            id,
            const VaultAndroidApp(
              packageName: 'com.example.bank',
              sha256CertFingerprints: [],
            ),
          ),
          throwsArgumentError,
        );
        await expectLater(
          c.linkAndroidApp(
            id,
            const VaultAndroidApp(
              packageName: 'com.example.bank',
              sha256CertFingerprints: ['AB:CD'],
            ),
          ),
          throwsArgumentError,
        );

        // Link with valid SHA-256 digest; merges second digest idempotently.
        expect(
          await c.linkAndroidApp(
            id,
            const VaultAndroidApp(
              packageName: 'com.example.bank',
              sha256CertFingerprints: [bankDigestHex],
              label: 'Example Bank',
            ),
          ),
          isTrue,
        );
        expect(
          await c.linkAndroidApp(
            id,
            const VaultAndroidApp(
              packageName: 'com.example.bank',
              sha256CertFingerprints: [bankDigestColon, secondDigestColon],
              label: 'Example Bank',
            ),
          ),
          isTrue,
        );

        // Server receives only formatVersion 1 ciphertext (no plaintext).
        expect(server.items[id]!.formatVersion, 1);
        expect(server.sent.last, isNot(contains('com.example.bank')));
        expect(server.sent.last, isNot(contains(bankDigestColon)));

        final linked = c.itemById(id)!.data.androidApps.single;
        expect(linked.packageName, 'com.example.bank');
        expect(linked.sha256CertFingerprints, [
          bankDigestColon,
          secondDigestColon,
        ]);

        // Search finds entries by linked app package name and label.
        c.search('com.example.bank');
        expect(c.visibleEntries.map((e) => e.id), [id]);
        c.search('');

        // Unlinking removes the link and clears any matching pending record.
        fakeLinks.pending.add(
          VaultPendingAndroidAppLink(
            accountKey: accountKey,
            itemId: id,
            app: const VaultAndroidApp(
              packageName: 'com.example.bank',
              sha256CertFingerprints: [bankDigestColon],
              label: 'Example Bank',
            ),
          ),
        );
        final revBefore = c.autofillRevision;
        expect(await c.unlinkAndroidApp(id, 'com.example.bank'), isTrue);
        expect(c.itemById(id)!.data.androidApps, isEmpty);
        expect(c.autofillRevision, greaterThan(revBefore));
        expect(fakeLinks.pending, isEmpty);
      },
    );

    test(
      'syncPendingAndroidAppLinks drains on unlock, drops orphans, and clears on sign-out',
      () async {
        final fakeLinks = _MemoryAppLinksStore();
        final setup = await unlocked();
        final id = await setup.save(
          const VaultItemData(
            kind: VaultItemKind.entry,
            name: 'Example Bank',
            url: 'https://bank.example',
            username: 'grace',
          ),
        );

        fakeLinks.pending.addAll([
          VaultPendingAndroidAppLink(
            accountKey: accountKey,
            itemId: id,
            app: const VaultAndroidApp(
              packageName: 'com.example.bank',
              sha256CertFingerprints: [bankDigestColon],
              label: 'Example Bank',
            ),
          ),
          const VaultPendingAndroidAppLink(
            accountKey: accountKey,
            itemId: 9999,
            app: VaultAndroidApp(
              packageName: 'com.deleted.app',
              sha256CertFingerprints: [bankDigestColon],
            ),
          ),
        ]);

        final c = server.controller(
          crypto,
          events: events.stream,
          session: session,
          autofillAppLinksStore: fakeLinks,
          accountKey: () => accountKey,
        );
        addTearDown(c.dispose);

        await c.load();
        await c.unlock(_password);

        // Both the valid link and the orphaned link were drained.
        expect(fakeLinks.pending, isEmpty);
        final stored = c.itemById(id)!.data.androidApps.single;
        expect(stored.packageName, 'com.example.bank');
        expect(stored.sha256CertFingerprints, [bankDigestColon]);
        expect(stored.label, 'Example Bank');

        // Re-queue a pending link, then sign out: pending links are wiped.
        fakeLinks.pending.add(
          VaultPendingAndroidAppLink(
            accountKey: accountKey,
            itemId: id,
            app: const VaultAndroidApp(
              packageName: 'com.another.app',
              sha256CertFingerprints: [bankDigestColon],
            ),
          ),
        );
        session.value = null;
        await Future<void>.delayed(Duration.zero);
        expect(fakeLinks.pending, isEmpty);
      },
    );
  });
}

class _MemoryAppLinksStore implements VaultAutofillAppLinksStore {
  final List<VaultPendingAndroidAppLink> pending = [];

  @override
  Future<List<VaultPendingAndroidAppLink>> listPending(
    String accountKey,
  ) async => [
    for (final link in pending)
      if (link.accountKey == accountKey) link,
  ];

  @override
  Future<void> removePending({
    required String accountKey,
    required int itemId,
    required String packageName,
  }) async {
    pending.removeWhere(
      (link) =>
          link.accountKey == accountKey &&
          link.itemId == itemId &&
          link.app.packageName == packageName,
    );
  }

  @override
  Future<void> removePendingPackage({
    required String accountKey,
    required String packageName,
    int? itemId,
  }) async {
    pending.removeWhere(
      (link) =>
          link.accountKey == accountKey &&
          link.app.packageName == packageName &&
          (itemId == null || link.itemId == itemId),
    );
  }

  @override
  Future<void> clearPendingForAccount(String accountKey) async {
    pending.removeWhere((link) => link.accountKey == accountKey);
  }
}
