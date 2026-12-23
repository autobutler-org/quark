import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/models/account_keys.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/recovery_phrase.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';

/// Argon2id's floor; the shipped cost is [KdfParams.standard].
const _cheap = KdfParams(opsLimit: 1, memLimit: 8192);

/// The account's auth salt.
final _salt = Uint8List.fromList(List.generate(16, (i) => i));

/// A Quark that stores one account's wrapped keys, as `/chat/keys/me` and
/// `/auth/recover/keys` would.
class _FakeQuark {
  WrappedChatKeys? stored;
  int puts = 0;
  int fetches = 0;

  /// When set, what every fetch of the stored keys waits on, as a Quark
  /// that took the connection but hasn't answered.
  Future<void>? stall;

  /// When set, what every upload of the keys throws.
  Object? putFails;

  Future<WrappedChatKeys?> fetchMine({String? sessionToken}) async {
    fetches++;
    if (stall case final s?) await s;
    return stored;
  }

  Future<void> putMine(WrappedChatKeys keys, {String? sessionToken}) async {
    if (putFails case final e?) throw e;
    puts++;
    stored = keys;
  }

  /// The recovery key and the raw phrase the last recovery fetch carried.
  String? recoveryKey;
  String? recoveryPhrase;

  Future<WrappedChatKeys?> fetchForRecovery({
    required String username,
    String? recoveryPhrase,
    String? recoveryKey,
  }) async {
    this.recoveryKey = recoveryKey;
    this.recoveryPhrase = recoveryPhrase;
    return stored;
  }

  /// What `/auth/recover` does with the keys it was sent.
  void recover(WrappedChatKeys keys) => stored = keys;
}

/// The chat identity lifecycle of #2416 on real libsodium: first sign-in,
/// later sign-in, a wrong password, recovery, a web reload and sign-out.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final keystore = <String, String>{};
  late _FakeQuark quark;
  late ChatCrypto crypto;

  ChatKeysController controller({
    bool persist = true,
    Duration publishTimeout = const Duration(seconds: 5),
    String? Function()? activeHost,
    Future<void> Function(String host)? forgetSearch,
  }) => ChatKeysController(
    forgetSearch: forgetSearch ?? (_) async {},
    publishTimeout: publishTimeout,
    activeHost: activeHost,
    loadCrypto: () async => crypto,
    fetchMine: quark.fetchMine,
    putMine: quark.putMine,
    fetchForRecovery: quark.fetchForRecovery,
    readCache: (key) async => keystore[key],
    writeCache: (key, value) async => keystore[key] = value,
    deleteCache: (key) async => keystore.remove(key),
    persist: persist,
    kdfParams: _cheap,
  );

  /// [phrase]'s recovery keys under [_salt], as the app derives them.
  AuthKeys phraseKeys(String phrase) {
    final keys = crypto.deriveRecoveryKeys(phrase, _salt, _cheap);
    addTearDown(keys.dispose);
    return keys;
  }

  /// Stores keys as an app from before #2430 made them: the first scheme,
  /// with a phrase wrap under Argon2id of [phrase], which recovery still
  /// opens. Returns the identity's box public key.
  Uint8List storeOldScheme({required String password, required String phrase}) {
    final identity = crypto.generateIdentity();
    quark.stored = WrappedChatKeys(
      publicKeys: identity.publicKeys,
      byPassword: crypto.wrap(identity, password, _cheap),
      byPhrase: crypto.wrap(identity, normalizeRecoveryPhrase(phrase), _cheap),
      kdfParams: _cheap,
    );
    return identity.box.publicKey;
  }

  setUpAll(() async {
    crypto = await ChatCrypto.load();
    // AppSettings keeps session tokens in the keystore too.
    mockSecureStorage();
  });

  setUp(() async {
    keystore.clear();
    quark = _FakeQuark();
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'One', 'hostAddress': 'http://one.local'},
      ]),
      'activeHostIndex': 0,
    });
    await AppSettings.instance.load();
    await AppSettings.instance.setSessionToken('session');
  });

  test('a first sign-in makes, wraps and uploads an identity', () async {
    final keys = controller();

    await keys.signedIn(password: 'first-password');

    expect(keys.isUnlocked, isTrue);
    expect(quark.puts, 1);
    final stored = quark.stored!;
    expect(stored.publicKeys.boxPublicKey, keys.identity!.box.publicKey);
    expect(keystore, hasLength(1));
  });

  /// Strips the KEM key from the stored keys, as a Quark holds keys stored
  /// before #5244.
  void dropStoredKem() {
    final s = quark.stored!;
    quark.stored = WrappedChatKeys(
      publicKeys: ChatPublicKeys(
        boxPublicKey: s.publicKeys.boxPublicKey,
        signPublicKey: s.publicKeys.signPublicKey,
      ),
      byPassword: s.byPassword,
      byPhrase: s.byPhrase,
      kdfParams: s.kdfParams,
    );
  }

  test('a sign-in publishes the KEM key keys stored before #5244 lack, '
      'wraps unchanged', () async {
    await controller().signedIn(password: 'first-password');
    dropStoredKem();
    final before = quark.stored!;
    final puts = quark.puts;

    final keys = controller();
    await keys.signedIn(password: 'first-password');

    expect(quark.puts, puts + 1);
    expect(quark.stored!.publicKeys.kemPublicKey, keys.identity!.kem.publicKey);
    expect(quark.stored!.byPassword.wrapped, before.byPassword.wrapped);
    expect(quark.stored!.byPhrase?.wrapped, before.byPhrase?.wrapped);

    // Published once.
    await controller().signedIn(password: 'first-password');
    expect(quark.puts, puts + 1);
  });

  test('a restart from the cache publishes a missing KEM key before it '
      'shows the identity', () async {
    await controller().signedIn(password: 'first-password');
    dropStoredKem();

    final restarted = controller();
    Uint8List? kemWhenUnlocked;
    restarted.addListener(() {
      if (restarted.isUnlocked && kemWhenUnlocked == null) {
        kemWhenUnlocked = quark.stored!.publicKeys.kemPublicKey;
      }
    });
    await restarted.start();

    expect(restarted.isUnlocked, isTrue);
    // Listeners open chats as soon as they hear of the identity, and a
    // channel key made then must already reach a Quark that has the key.
    expect(kemWhenUnlocked, restarted.identity!.kem.publicKey);
  });

  test('a cached restart fetches the stored keys once', () async {
    await controller().signedIn(password: 'first-password');
    quark.fetches = 0;

    final restarted = controller();
    await restarted.start();
    // Let refreshPhraseWrapStatus, if it ran, finish.
    await pumpEventQueue();

    expect(restarted.isUnlocked, isTrue);
    expect(quark.fetches, 1);
  });

  test('a failed KEM publish on a cached restart still unlocks', () async {
    await controller().signedIn(password: 'first-password');
    dropStoredKem();
    quark.putFails = Exception('refused');

    final restarted = controller();
    await restarted.start();

    expect(restarted.isUnlocked, isTrue);
    expect(quark.stored!.publicKeys.kemPublicKey, isNull);
  });

  test('a Quark that never answers on a cached restart unlocks after the '
      'publish timeout', () async {
    await controller().signedIn(password: 'first-password');
    quark.stall = Completer<void>().future;

    final restarted = controller(
      publishTimeout: const Duration(milliseconds: 50),
    );
    await restarted.start();

    expect(restarted.isUnlocked, isTrue);
  });

  test('stored keys of another identity are never overwritten with this '
      "one's public keys", () async {
    await controller().signedIn(password: 'first-password');
    final other = crypto.generateIdentity();
    addTearDown(other.dispose);
    final s = quark.stored!;
    quark.stored = WrappedChatKeys(
      publicKeys: ChatPublicKeys(
        boxPublicKey: other.box.publicKey,
        signPublicKey: other.sign.publicKey,
      ),
      byPassword: s.byPassword,
      byPhrase: s.byPhrase,
      kdfParams: s.kdfParams,
    );
    final puts = quark.puts;

    final restarted = controller();
    await restarted.start();
    await restarted.republishKeys();

    expect(quark.puts, puts);
    expect(quark.stored!.publicKeys.boxPublicKey, other.box.publicKey);
  });

  test('a host switch during the awaited publish neither writes nor sets '
      'the identity', () async {
    var host = 'http://a.local';
    String? activeHost() => host;
    await controller(
      activeHost: activeHost,
    ).signedIn(password: 'first-password');
    dropStoredKem();
    final puts = quark.puts;
    final answer = Completer<void>();
    quark.stall = answer.future;

    final restarted = controller(activeHost: activeHost);
    final started = restarted.start();
    await pumpEventQueue();
    expect(quark.fetches, greaterThan(0), reason: 'the publish is waiting');
    host = 'http://c.local';
    answer.complete();
    await started;

    expect(quark.puts, puts);
    expect(restarted.isUnlocked, isFalse);
  });

  test('another account signing in on the same Quark during the publish '
      'gets no write', () async {
    final keys = controller();
    await keys.signedIn(password: 'first-password');
    dropStoredKem();
    final puts = quark.puts;
    final answer = Completer<void>();
    quark.stall = answer.future;

    final published = keys.republishKeys();
    await pumpEventQueue();
    await AppSettings.instance.setSessionToken('another-account');
    answer.complete();
    await published;

    expect(quark.puts, puts);
    expect(quark.stored!.publicKeys.kemPublicKey, isNull);
  });

  test('republishKeys publishes a missing KEM key once unlocked', () async {
    final keys = controller();
    await keys.signedIn(password: 'first-password');
    dropStoredKem();

    await keys.republishKeys();

    expect(quark.stored!.publicKeys.kemPublicKey, keys.identity!.kem.publicKey);
  });

  test('a later sign-in unwraps the same identity', () async {
    await controller().signedIn(password: 'first-password');
    final published = quark.stored!.publicKeys.signPublicKey;

    final again = controller();
    await again.signedIn(password: 'first-password');

    expect(quark.puts, 1);
    expect(again.identity!.sign.publicKey, published);
  });

  test('a wrong password stays locked with Errors-readable text', () async {
    await controller().signedIn(password: 'first-password');
    final keys = controller();

    Object? thrown;
    try {
      await keys.unlock('not-the-password');
    } catch (e) {
      thrown = e;
    }

    expect(
      Errors.message(thrown, 'unlock your messages'),
      Errors.chatKeysWrongPassword,
    );
    expect(keys.isUnlocked, isFalse);
  });

  test('recovery re-wraps the same keypair under the new password, its '
      'old-scheme phrase wrap opened by the typed phrase', () async {
    final box = storeOldScheme(
      password: 'old-password',
      phrase: 'apple bread cloud',
    );

    // Typed with capitals and spaces around it, as the Quark accepts.
    final keys = phraseKeys('  Apple Bread Cloud ');
    final rewrapped = await controller().keysForRecovery(
      username: 'grace',
      recoveryPhrase: '  Apple Bread Cloud ',
      recoveryKeys: keys,
      newPassword: 'new-password',
      authSalt: _salt,
    );
    expect(quark.recoveryKey, keys.authKey);
    quark.recover(rewrapped);

    final after = controller();
    await after.signedIn(password: 'new-password');
    expect(after.identity!.box.publicKey, box);
    expect(
      () => controller().unlock('old-password'),
      throwsA(isA<MessageException>()),
    );
    // The phrase still opens it, now under its key, for the next recovery.
    expect(rewrapped.kdfParams.alg, KdfParams.phraseSplitAlgorithm);
    final next = await controller().keysForRecovery(
      username: 'grace',
      recoveryPhrase: 'apple bread cloud',
      recoveryKeys: phraseKeys('apple bread cloud'),
      newPassword: 'newer-password',
      authSalt: _salt,
    );
    expect(next.publicKeys.boxPublicKey, box);
  });

  test('a wrong phrase fails before anything is re-wrapped', () async {
    storeOldScheme(password: 'old-password', phrase: 'apple bread cloud');

    await expectLater(
      controller().keysForRecovery(
        username: 'grace',
        recoveryPhrase: 'wrong phrase',
        recoveryKeys: phraseKeys('wrong phrase'),
        newPassword: 'new-password',
        authSalt: _salt,
      ),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          Errors.chatKeysWrongPhrase,
        ),
      ),
    );
  });

  test('keys with no phrase wrap get a new identity at recovery', () async {
    await controller().signedIn(password: 'old-password');
    final old = quark.stored!.publicKeys.boxPublicKey;

    final fresh = await controller().keysForRecovery(
      username: 'grace',
      recoveryPhrase: 'apple bread cloud',
      recoveryKeys: phraseKeys('apple bread cloud'),
      newPassword: 'new-password',
      authSalt: _salt,
    );

    expect(fresh.publicKeys.boxPublicKey, isNot(old));
    expect(fresh.byPhrase, isNotNull);
  });

  test(
    'without a cache a reload needs an unlock; with one it restores',
    () async {
      await controller(persist: false).signedIn(password: 'pw');
      expect(keystore, isEmpty);
      await controller().signedIn(password: 'pw');

      final web = controller(persist: false);
      await web.start();
      expect(web.isUnlocked, isFalse);
      await web.unlock('pw');
      expect(web.isUnlocked, isTrue);

      final native = controller();
      await native.start();
      expect(native.isUnlocked, isTrue);
      expect(
        native.identity!.box.publicKey,
        quark.stored!.publicKeys.boxPublicKey,
      );
    },
  );

  group('the split-key scheme (#2430)', () {
    final salt = _salt;

    test(
      'a first sign-in with an auth salt wraps under the wrap key',
      () async {
        final keys = controller();
        await keys.signedIn(password: 'pw-one', authSalt: salt);

        final stored = quark.stored!;
        expect(stored.kdfParams.isSplit, isTrue);
        expect(stored.toJson()['kdfParams']['alg'], KdfParams.splitAlgorithm);
        // The auth salt is the wrap's salt, so the password alone re-derives.
        expect(stored.byPassword.salt, salt);
        // No longer Argon2id of the password used directly.
        expect(
          () => crypto.unwrap(stored.byPassword, 'pw-one', stored.kdfParams),
          throwsA(isA<MessageException>()),
        );
      },
    );

    test('a split wrap opens through the local unlock, with no salt handed '
        'in', () async {
      final first = controller();
      await first.signedIn(password: 'pw-one', authSalt: salt);
      final box = first.identity!.box.publicKey;

      final reloaded = controller(persist: false);
      await reloaded.unlock('pw-one');

      expect(reloaded.identity!.box.publicKey, box);
      expect(quark.puts, 1);
      await expectLater(
        controller(persist: false).unlock('pw-two'),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.chatKeysWrongPassword,
          ),
        ),
      );
    });

    test('a first-scheme wrap is opened and re-wrapped at sign-in', () async {
      final box = storeOldScheme(password: 'pw-one', phrase: 'a b c');
      final old = quark.stored!;
      final puts = quark.puts;

      final upgraded = controller();
      await upgraded.signedIn(password: 'pw-one', authSalt: salt);

      expect(upgraded.identity!.box.publicKey, box);
      expect(quark.puts, puts + 1);
      final stored = quark.stored!;
      expect(stored.kdfParams.isSplit, isTrue);
      expect(stored.byPassword.salt, salt);
      expect(stored.publicKeys.boxPublicKey, box);
      // The phrase wrap is carried over untouched and still opens.
      expect(stored.byPhrase!.wrapped, old.byPhrase!.wrapped);
      final recovered = await controller().keysForRecovery(
        username: 'grace',
        recoveryPhrase: 'a b c',
        recoveryKeys: phraseKeys('a b c'),
        newPassword: 'pw-two',
        authSalt: salt,
      );
      expect(recovered.publicKeys.boxPublicKey, box);
      expect(recovered.kdfParams.isSplit, isTrue);

      // And it is not re-wrapped again.
      await controller().signedIn(password: 'pw-one', authSalt: salt);
      expect(quark.puts, puts + 1);
    });

    test('a wrong password re-wraps nothing', () async {
      await controller().signedIn(password: 'pw-one');

      await expectLater(
        controller().signedIn(password: 'pw-two', authSalt: salt),
        throwsA(isA<MessageException>()),
      );
      expect(quark.puts, 1);
      expect(quark.stored!.kdfParams.isSplit, isFalse);
    });

    test('with no auth salt the first scheme stays', () async {
      await controller().signedIn(password: 'pw-one');
      await controller().signedIn(password: 'pw-one');

      expect(quark.puts, 1);
      expect(quark.stored!.kdfParams.alg, KdfParams.algorithm);
    });

    group('a phrase the app generated', () {
      late AuthKeys phrase;
      setUp(() {
        phrase = crypto.deriveRecoveryKeys('apple-bread-cloud', salt, _cheap);
      });
      tearDown(() => phrase.dispose());

      test('new keys are uploaded with their phrase wrap under it', () async {
        final keys = controller();
        final sent = await keys.signedIn(
          password: 'pw-one',
          phraseWrapKey: phrase.wrapKey,
          authSalt: salt,
        );

        final stored = quark.stored!;
        expect(sent!.toJson(), stored.toJson());
        expect(stored.kdfParams.alg, KdfParams.phraseSplitAlgorithm);
        expect(stored.kdfParams.isSplit, isTrue);
        expect(stored.byPhrase!.salt, salt);
        expect(
          crypto.unwrapWithKey(stored.byPhrase!, phrase.wrapKey).seeds,
          keys.identity!.seeds,
        );
        // Not Argon2id of the phrase used directly.
        expect(
          () => crypto.unwrap(
            stored.byPhrase!,
            'apple-bread-cloud',
            stored.kdfParams,
          ),
          throwsA(isA<MessageException>()),
        );
        // The password wrap still opens through the local unlock.
        await controller(persist: false).unlock('pw-one');
      });

      test('stored keys come back re-wrapped under it, and are not '
          'uploaded', () async {
        await controller().signedIn(password: 'pw-one', authSalt: salt);
        final before = quark.stored!;
        final puts = quark.puts;

        final keys = controller();
        final sent = await keys.signedIn(
          password: 'pw-one',
          phraseWrapKey: phrase.wrapKey,
          authSalt: salt,
        );

        expect(quark.puts, puts);
        expect(quark.stored!.toJson(), before.toJson());
        expect(sent!.kdfParams.alg, KdfParams.phraseSplitAlgorithm);
        expect(sent.byPassword.wrapped, before.byPassword.wrapped);
        expect(sent.publicKeys.boxPublicKey, keys.identity!.box.publicKey);
        expect(
          crypto.unwrapWithKey(sent.byPhrase!, phrase.wrapKey).seeds,
          keys.identity!.seeds,
        );
      });

      test('without it a sign-in returns nothing to send', () async {
        expect(
          await controller().signedIn(password: 'pw-one', authSalt: salt),
          isNull,
        );
      });

      test('recovery fetches by key, opens under it, and keeps it', () async {
        final first = controller();
        await first.signedIn(
          password: 'pw-one',
          phraseWrapKey: phrase.wrapKey,
          authSalt: salt,
        );
        final box = first.identity!.box.publicKey;

        final rewrapped = await controller().keysForRecovery(
          username: 'grace',
          recoveryPhrase: 'Apple-Bread-Cloud',
          recoveryKeys: phrase,
          newPassword: 'pw-two',
          authSalt: salt,
        );

        expect(quark.recoveryKey, phrase.authKey);
        expect(rewrapped.publicKeys.boxPublicKey, box);
        expect(rewrapped.kdfParams.alg, KdfParams.phraseSplitAlgorithm);
        expect(
          crypto
              .unwrapWithKey(rewrapped.byPhrase!, phrase.wrapKey)
              .box
              .publicKey,
          box,
        );
      });

      test('an old-scheme phrase wrap opens with the typed phrase, and comes '
          "back under the phrase's key", () async {
        final box = storeOldScheme(password: 'pw-one', phrase: 'old phrase');
        final old = phraseKeys('Old Phrase');

        final rewrapped = await controller().keysForRecovery(
          username: 'grace',
          recoveryPhrase: 'Old Phrase',
          recoveryKeys: old,
          newPassword: 'pw-two',
          authSalt: salt,
        );

        expect(quark.recoveryKey, old.authKey);
        expect(rewrapped.publicKeys.boxPublicKey, box);
        expect(rewrapped.kdfParams.alg, KdfParams.phraseSplitAlgorithm);
        expect(
          crypto.unwrapWithKey(rewrapped.byPhrase!, old.wrapKey).box.publicKey,
          box,
        );
      });

      test('a legacy recovery fetches with the raw phrase and moves the wrap '
          'to the new phrase', () async {
        final box = storeOldScheme(password: 'pw-one', phrase: 'old phrase');
        final next = phraseKeys('a brand new phrase');

        final rewrapped = await controller().keysForRecovery(
          username: 'grace',
          recoveryPhrase: 'Old Phrase',
          newPhraseWrapKey: next.wrapKey,
          newPassword: 'pw-two',
          authSalt: salt,
        );

        expect(quark.recoveryPhrase, 'Old Phrase');
        expect(quark.recoveryKey, isNull);
        expect(rewrapped.kdfParams.alg, KdfParams.phraseSplitAlgorithm);
        expect(
          crypto.unwrapWithKey(rewrapped.byPhrase!, next.wrapKey).box.publicKey,
          box,
        );
      });
    });

    test('an unknown scheme is refused, not guessed at', () {
      expect(
        () => KdfParams.fromJson({
          'alg': 'something-else',
          'opsLimit': 1,
          'memLimit': 8192,
        }),
        throwsFormatException,
      );
    });
  });

  group('a password change (#3022)', () {
    Matcher wrongCurrentPassword() => throwsA(
      isA<MessageException>().having(
        (e) => e.message,
        'message',
        Errors.wrongCurrentPassword,
      ),
    );

    test('re-wraps the same identity under the new password, and uploads '
        'nothing', () async {
      final phrase = phraseKeys('apple-bread-cloud');
      final first = controller();
      await first.signedIn(
        password: 'pw-one',
        phraseWrapKey: phrase.wrapKey,
        authSalt: _salt,
      );
      final box = first.identity!.box.publicKey;
      final before = quark.stored!;
      final puts = quark.puts;

      final rewrapped = (await controller().keysForPasswordChange(
        currentPassword: 'pw-one',
        newPassword: 'pw-two',
        authSalt: _salt,
      ))!;

      // `PUT /auth/password` stores it, not this call.
      expect(quark.puts, puts);
      expect(quark.stored!.toJson(), before.toJson());
      expect(rewrapped.publicKeys.boxPublicKey, box);
      expect(rewrapped.byPassword.salt, _salt);
      expect(rewrapped.byPassword.wrapped, isNot(before.byPassword.wrapped));
      // The recovery phrase has not changed, so neither has its wrap.
      expect(rewrapped.byPhrase!.wrapped, before.byPhrase!.wrapped);
      expect(rewrapped.byPhrase!.salt, before.byPhrase!.salt);
      expect(rewrapped.kdfParams.toJson(), before.kdfParams.toJson());
      expect(rewrapped.kdfParams.alg, KdfParams.phraseSplitAlgorithm);

      // What the Quark does with the request.
      quark.stored = rewrapped;
      final after = controller(persist: false);
      await after.signedIn(password: 'pw-two', authSalt: _salt);
      expect(after.identity!.box.publicKey, box);
      await expectLater(
        controller(persist: false).unlock('pw-one'),
        throwsA(isA<MessageException>()),
      );
      // The phrase still opens it, for the next recovery.
      expect(
        crypto.unwrapWithKey(rewrapped.byPhrase!, phrase.wrapKey).box.publicKey,
        box,
      );
    });

    test('keys with no phrase wrap come back without one', () async {
      await controller().signedIn(password: 'pw-one', authSalt: _salt);

      final rewrapped = (await controller().keysForPasswordChange(
        currentPassword: 'pw-one',
        newPassword: 'pw-two',
        authSalt: _salt,
      ))!;

      expect(rewrapped.byPhrase, isNull);
      expect(rewrapped.kdfParams.alg, KdfParams.splitAlgorithm);
    });

    test('first-scheme keys move to the split scheme under the new '
        'password', () async {
      final box = storeOldScheme(password: 'pw-one', phrase: 'a b c');
      final old = quark.stored!;
      final puts = quark.puts;

      final rewrapped = (await controller().keysForPasswordChange(
        currentPassword: 'pw-one',
        newPassword: 'pw-two',
        authSalt: _salt,
      ))!;

      expect(quark.puts, puts);
      expect(rewrapped.kdfParams.alg, KdfParams.splitAlgorithm);
      expect(rewrapped.byPassword.salt, _salt);
      // The old phrase wrap is carried over untouched, at the cost it records.
      expect(rewrapped.byPhrase!.wrapped, old.byPhrase!.wrapped);
      expect(rewrapped.kdfParams.opsLimit, old.kdfParams.opsLimit);
      expect(rewrapped.kdfParams.memLimit, old.kdfParams.memLimit);

      quark.stored = rewrapped;
      final after = controller(persist: false);
      await after.unlock('pw-two');
      expect(after.identity!.box.publicKey, box);
      // And the phrase still recovers it.
      final recovered = await controller().keysForRecovery(
        username: 'grace',
        recoveryPhrase: 'a b c',
        recoveryKeys: phraseKeys('a b c'),
        newPassword: 'pw-three',
        authSalt: _salt,
      );
      expect(recovered.publicKeys.boxPublicKey, box);
    });

    test('a wrong current password fails before anything is re-wrapped, in '
        'either scheme', () async {
      await controller().signedIn(password: 'pw-one', authSalt: _salt);
      final puts = quark.puts;

      await expectLater(
        controller().keysForPasswordChange(
          currentPassword: 'not-the-password',
          newPassword: 'pw-two',
          authSalt: _salt,
        ),
        wrongCurrentPassword(),
      );
      expect(quark.puts, puts);

      storeOldScheme(password: 'pw-one', phrase: 'a b c');
      await expectLater(
        controller().keysForPasswordChange(
          currentPassword: 'not-the-password',
          newPassword: 'pw-two',
          authSalt: _salt,
        ),
        wrongCurrentPassword(),
      );
      expect(quark.puts, puts);
    });

    test('an account with no keys has nothing to carry over', () async {
      expect(
        await controller().keysForPasswordChange(
          currentPassword: 'pw-one',
          newPassword: 'pw-two',
          authSalt: _salt,
        ),
        isNull,
      );
      expect(quark.puts, 0);
    });

    test('the unlocked identity is left as it was', () async {
      final keys = controller();
      await keys.signedIn(password: 'pw-one', authSalt: _salt);
      final identity = keys.identity;
      var notified = 0;
      keys.addListener(() => notified++);

      await keys.keysForPasswordChange(
        currentPassword: 'pw-one',
        newPassword: 'pw-two',
        authSalt: _salt,
      );

      expect(keys.identity, same(identity));
      expect(notified, 0);
      // Still usable: the change disposed its own copy, not this one.
      expect(
        keys.identity!.box.publicKey,
        quark.stored!.publicKeys.boxPublicKey,
      );
    });
  });

  test('only signing out forgets the messages saved for search', () async {
    final forgotten = <String>[];
    final keys = controller(
      activeHost: () => 'https://quark.local',
      forgetSearch: (host) async => forgotten.add(host),
    );
    await keys.signedIn(password: 'pw');
    expect(keys.identityHost, 'https://quark.local');

    await keys.lock();
    expect(forgotten, isEmpty);
    await keys.lock(forget: true);
    expect(forgotten, ['https://quark.local']);
  });

  test('signing out locks and forgets the cached identity', () async {
    final keys = controller();
    await keys.start();
    await keys.signedIn(password: 'pw');
    expect(keystore, isNotEmpty);

    await AppSettings.instance.setSessionToken(null);
    await pumpEventQueue();

    expect(keys.isUnlocked, isFalse);
    expect(keys.needsRecoveryPhraseWrap, isFalse);
    expect(keystore, isEmpty);
  });

  group('missing recovery phrase wrap (#3530)', () {
    test('needsRecoveryPhraseWrap reflects stored byPhrase and updates via '
        'markPhraseWrapped and refreshPhraseWrapStatus', () async {
      final first = controller();
      await first.signedIn(password: 'pw', authSalt: _salt);
      expect(first.needsRecoveryPhraseWrap, isTrue);

      first.markPhraseWrapped();
      expect(first.needsRecoveryPhraseWrap, isFalse);

      // Cached restore starts false while unknown, then refreshes from Quark.
      final restored = controller();
      await restored.start();
      await pumpEventQueue();
      expect(restored.isUnlocked, isTrue);
      expect(restored.needsRecoveryPhraseWrap, isTrue);

      // With a phrase wrap stored, both signedIn and restore keep it false.
      quark.stored = null;
      final phrase = phraseKeys('apple bread cloud');
      await controller().signedIn(
        password: 'pw-two',
        phraseWrapKey: phrase.wrapKey,
        authSalt: _salt,
      );
      expect(quark.stored!.byPhrase, isNotNull);
      final signed = controller();
      await signed.signedIn(password: 'pw-two', authSalt: _salt);
      expect(signed.needsRecoveryPhraseWrap, isFalse);
    });

    test('keysForRecoveryPhraseWrap re-wraps existing identity under both '
        'password and phrase without replacing keys', () async {
      await controller().signedIn(password: 'pw', authSalt: _salt);
      final originalBox = quark.stored!.publicKeys.boxPublicKey;

      await expectLater(
        controller().keysForRecoveryPhraseWrap(
          currentPassword: 'wrong-password',
          phraseWrapKey: phraseKeys('apple bread cloud').wrapKey,
          authSalt: _salt,
        ),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.wrongCurrentPassword,
          ),
        ),
      );

      final phrase = phraseKeys('apple bread cloud');
      final wrapped = (await controller().keysForRecoveryPhraseWrap(
        currentPassword: 'pw',
        phraseWrapKey: phrase.wrapKey,
        authSalt: _salt,
      ))!;
      expect(wrapped.publicKeys.boxPublicKey, originalBox);
      expect(wrapped.byPhrase, isNotNull);
      expect(wrapped.kdfParams.alg, KdfParams.phraseSplitAlgorithm);

      // Recovery using the added wrap opens the exact original identity.
      quark.recover(wrapped);
      final recovered = await controller().keysForRecovery(
        username: 'grace',
        recoveryPhrase: 'apple bread cloud',
        recoveryKeys: phrase,
        newPassword: 'new-pw',
        authSalt: _salt,
      );
      expect(recovered.publicKeys.boxPublicKey, originalBox);
    });
  });
}
