import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/account_keys.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/models/chat_poll.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Argon2id's floor, so the suite spends its time on logic rather than the
/// KDF. The shipped cost is [KdfParams.standard].
const _cheap = KdfParams(opsLimit: 1, memLimit: 8192);

/// Real libsodium, built for the test host by the `sodium` package's build
/// hook (#2416).
void main() {
  late ChatCrypto crypto;

  setUpAll(() async => crypto = await ChatCrypto.load());

  test('a grant message carries a negative pseudonym as Go writes it', () {
    // Go's chatutil.GrantMessage writes uint64(n): two's complement (#2949).
    final message = crypto.grantMessage(
      channelId: 5,
      version: 1,
      userId: -7606701978878848,
      sealedKey: Uint8List(0),
    );
    final at = utf8.encode('quark-chat-grant-v2').length + 1 + 16;

    expect(message.sublist(at, at + 8), [
      0xff,
      0xe4,
      0xf9,
      0xbe,
      0xae,
      0xa2,
      0xfc,
      0x80,
    ]);
  });

  // #5244: the same vector as Go's TestGrantMessageVector in
  // internal/chat/channel_keys_test.go, so the two sides agree byte for byte.
  test('a grant message and its signature match the Go vector', () {
    String hex(List<int> bytes) =>
        bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final message = crypto.grantMessage(
      channelId: 7,
      version: 2,
      userId: 42,
      sealedKey: Uint8List(ChatCrypto.sealedKeyBytes)
        ..fillRange(0, ChatCrypto.sealedKeyBytes, 0xab),
    );
    final signer = crypto.sodium.crypto.sign.seedKeyPair(
      crypto.sodium.secureCopy(Uint8List(32)..fillRange(0, 32, 0x42)),
    );

    expect(
      hex(message),
      '717561726b2d636861742d6772616e742d763200000000000000000700000000000000'
      '02000000000000002a0c901a0b9776a5067da674a565bd61b8f12100cf7f0d51641be1'
      '6e14d5574970',
    );
    // Go's Ed25519 signature over it, from the seed of 32 bytes of 0x42.
    final goSignature = Uint8List.fromList([
      for (final pair in RegExp('..').allMatches(
        'b567da1c8c154d19e9a16e981232452316c13e729fb2a3c1ede9c3c1107cbdca'
        '0079b6026f7254dde204a26671834b35dd9f4911768497ce84ef96bc6dd01905',
      ))
        int.parse(pair.group(0)!, radix: 16),
    ]);
    expect(crypto.verify(message, goSignature, signer.publicKey), isTrue);
  });

  test('the KEM keypair is X-Wing, derived stably from the box seed', () {
    final seeds = Uint8List.fromList(List.generate(64, (i) => i));
    final account = crypto.identityFromSeeds(Uint8List.fromList(seeds));
    final again = crypto.identityFromSeeds(Uint8List.fromList(seeds));
    final otherSign = crypto.identityFromSeeds(
      Uint8List.fromList(seeds)..[63] ^= 1,
    );
    final otherBox = crypto.identityFromSeeds(
      Uint8List.fromList(seeds)..[0] ^= 1,
    );

    expect(crypto.sodium.crypto.kem.primitive, 'xwing');
    expect(account.kem.publicKey, hasLength(1216));
    expect(again.kem.publicKey, account.kem.publicKey);
    expect(otherSign.kem.publicKey, account.kem.publicKey);
    expect(otherBox.kem.publicKey, isNot(account.kem.publicKey));
    expect(account.seeds, seeds, reason: 'the wrapped seeds are unchanged');
    expect(account.publicKeys.kemPublicKey, account.kem.publicKey);
    expect(
      crypto.channelIdentity(account, 42).kem.publicKey,
      isNot(account.kem.publicKey),
    );
    expect(
      crypto.channelIdentity(account, 42).kem.publicKey,
      crypto.channelIdentity(again, 42).kem.publicKey,
    );
  });

  // #5244: a fixed vector, worked out independently in Go: HKDF-SHA256 of the
  // box seed (seeds 0..31, no salt, info quark-chat-kem-v1, 32 bytes), then
  // X-Wing's key generation from the standard library (SHAKE256 to 96 bytes,
  // ML-KEM-768 from the first 64, X25519 from the last 32), and
  // BLAKE2b-256 of the 1216-byte public key.
  test('the KEM public key matches the Go vector', () {
    final account = crypto.identityFromSeeds(
      Uint8List.fromList(List.generate(64, (i) => i)),
    );
    final digest = crypto.sodium.crypto.genericHash(
      message: account.kem.publicKey,
      outLen: 32,
    );

    expect(
      digest.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      '7422dca6a8b6e817d0417178f1e3e491d645fd217a3f6c0757857c48b962e5f5',
    );
  });

  // #2949: a fixed vector, worked out independently with Go's x/crypto
  // (HKDF-SHA256, X25519 over SHA-512 of the box seed as libsodium's
  // crypto_box_seed_keypair does, Ed25519 from the sign seed).
  test('a channel identity is derived from the seeds and the channel id', () {
    final account = crypto.identityFromSeeds(
      Uint8List.fromList(List.generate(64, (i) => i)),
    );
    String hex(Uint8List bytes) =>
        bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

    final in42 = crypto.channelIdentity(account, 42);
    final in43 = crypto.channelIdentity(account, 43);

    expect(
      hex(in42.box.publicKey),
      '0596a2c36ef66b8e3cd21fbdd3c215ac16a3ff13e5bf6d14c642dbcaa91bac55',
    );
    expect(
      hex(in42.sign.publicKey),
      '63033a29b5978c998de3c0e644c131575a29a632ac9a24f659476e08e96fa11b',
    );
    expect(
      hex(in43.box.publicKey),
      '24fd243eb3ade8dff72575a797dd8d4339c8874398e3bb1cf8ab1a66b09ad97e',
    );
    expect(
      hex(in43.sign.publicKey),
      'ffa6d50753d651d99a25d87c4445e4582c55df5c034c6ed782016066124c9112',
    );
    expect(in42.box.publicKey, isNot(account.box.publicKey));
    expect(in42.sign.publicKey, isNot(account.sign.publicKey));
    expect(
      crypto.channelIdentity(account, 42).seeds,
      in42.seeds,
      reason: 'every device derives the same keys',
    );
  });

  test('wrap and unwrap round-trip the identity', () {
    final identity = crypto.generateIdentity();
    final wrapped = crypto.wrap(identity, 'hunter22-password', _cheap);

    final opened = crypto.unwrap(wrapped, 'hunter22-password', _cheap);

    expect(opened.box.publicKey, identity.box.publicKey);
    expect(opened.sign.publicKey, identity.sign.publicKey);
    expect(opened.seeds, identity.seeds);
  });

  test('a wrong password fails with text Errors shows as written', () {
    final wrapped = crypto.wrap(crypto.generateIdentity(), 'right-one', _cheap);

    Object? thrown;
    try {
      crypto.unwrap(wrapped, 'wrong-one', _cheap);
    } catch (e) {
      thrown = e;
    }

    expect(thrown, isA<MessageException>());
    expect(
      Errors.message(thrown, 'unlock your messages'),
      Errors.chatKeysWrongPassword,
    );
  });

  group('the auth key and the wrap key (#2430)', () {
    final salt = Uint8List.fromList(List.generate(16, (i) => i));

    // Computed outside this codebase, with Go's x/crypto argon2.IDKey (3
    // passes, 64 MiB, 1 lane, 32 bytes) and hkdf.New(sha256, master, nil,
    // info). Accounts depend on this never changing.
    test('the construction is pinned by a fixed vector', () {
      final keys = crypto.deriveAuthKeys(
        'correct horse battery staple',
        salt,
        KdfParams.standard,
      );
      addTearDown(keys.dispose);

      expect(keys.authKey, 'zNR6rA8kTcAq8wwj0fjQh9lSZ0A3+VNjah0pZEMf7XU=');
      expect(
        base64Encode(keys.wrapKey.extractBytes()),
        '86clZ5J4USYne0XSCwtbUF08VSvRFsNNoWs83OX+5i4=',
      );
    });

    test('is deterministic, and the two keys differ', () {
      final a = crypto.deriveAuthKeys('one-password', salt, _cheap);
      final b = crypto.deriveAuthKeys('one-password', salt, _cheap);
      addTearDown(a.dispose);
      addTearDown(b.dispose);

      expect(a.authKey, b.authKey);
      expect(a.wrapKey.extractBytes(), b.wrapKey.extractBytes());
      expect(base64Decode(a.authKey), hasLength(32));
      expect(base64Decode(a.authKey), isNot(a.wrapKey.extractBytes()));
    });

    test('another password or another salt gives other keys', () {
      final a = crypto.deriveAuthKeys('one-password', salt, _cheap);
      final b = crypto.deriveAuthKeys('two-password', salt, _cheap);
      final c = crypto.deriveAuthKeys('one-password', Uint8List(16), _cheap);
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      addTearDown(c.dispose);

      expect(b.authKey, isNot(a.authKey));
      expect(c.authKey, isNot(a.authKey));
    });

    test('the wrap key opens its wrap, and the auth key does not', () {
      final identity = crypto.generateIdentity();
      final keys = crypto.deriveAuthKeys('one-password', salt, _cheap);
      addTearDown(keys.dispose);
      final wrapped = crypto.wrapWithKey(identity, keys.wrapKey, salt);

      expect(wrapped.salt, salt);
      expect(crypto.unwrapWithKey(wrapped, keys.wrapKey).seeds, identity.seeds);

      final authKey = crypto.channelKeyFromBytes(base64Decode(keys.authKey));
      addTearDown(authKey.dispose);
      expect(
        () => crypto.unwrapWithKey(wrapped, authKey),
        throwsA(isA<MessageException>()),
      );
    });
  });

  group('the recovery key and the phrase wrap key (#2430)', () {
    final salt = Uint8List.fromList(List.generate(16, (i) => i));

    // Computed the same way as the auth key's vector above, with info
    // "recovery-auth" and "recovery-wrap". The Quark stores only a hash of
    // the recovery key, so accounts depend on this never changing. The phrase
    // is six words, the length every phrase had before #2783: those accounts
    // recover with the keys this derives, so a longer new phrase must not
    // change what a short one derives.
    test('the construction is pinned by a fixed vector, a legacy six-word '
        'phrase', () {
      final keys = crypto.deriveRecoveryKeys(
        'abandon-ability-able-about-above-absent',
        salt,
        KdfParams.standard,
      );
      addTearDown(keys.dispose);

      expect(keys.authKey, 'mvSfNFyawdUYP8Sp/ldQ6Zg+ka7XSRpmfJyOYFcprBQ=');
      expect(
        base64Encode(keys.wrapKey.extractBytes()),
        'CbygRxFkwv/F4MG7jK/3wAgXqQt6CXwXlehXx4HYWO0=',
      );
    });

    test('the phrase is normalized, and the keys are not the password '
        "construction's", () {
      final typed = crypto.deriveRecoveryKeys('  Apple-Bread ', salt, _cheap);
      final clean = crypto.deriveRecoveryKeys('apple-bread', salt, _cheap);
      final asPassword = crypto.deriveAuthKeys('apple-bread', salt, _cheap);
      addTearDown(typed.dispose);
      addTearDown(clean.dispose);
      addTearDown(asPassword.dispose);

      expect(typed.authKey, clean.authKey);
      expect(clean.authKey, isNot(asPassword.authKey));
      expect(
        clean.wrapKey.extractBytes(),
        isNot(asPassword.wrapKey.extractBytes()),
      );
    });
  });

  test('each wrap draws a fresh salt and nonce', () {
    final identity = crypto.generateIdentity();
    final a = crypto.wrap(identity, 'same', _cheap);
    final b = crypto.wrap(identity, 'same', _cheap);

    expect(a.salt, isNot(b.salt));
    expect(a.wrapped, isNot(b.wrapped));
  });

  test('a sealed grant opens only for its recipient, intact', () {
    final alice = crypto.generateIdentity();
    final bob = crypto.generateIdentity();
    final key = crypto.newChannelKey().extractBytes();

    final sealed = crypto.seal(key, bob.kem.publicKey);

    expect(sealed, hasLength(ChatCrypto.sealedKeyBytes));
    expect(ChatCrypto.sealedKeyBytes, 1168);
    expect(crypto.openSealed(sealed, bob), key);
    expect(() => crypto.openSealed(sealed, alice), throwsA(anything));
    expect(
      crypto.seal(key, bob.kem.publicKey),
      isNot(sealed),
      reason: 'every grant encapsulates afresh',
    );
    for (final at in [0, 1119, 1120, ChatCrypto.sealedKeyBytes - 1]) {
      final tampered = Uint8List.fromList(sealed)..[at] ^= 1;
      expect(
        () => crypto.openSealed(tampered, bob),
        throwsA(anything),
        reason: 'byte $at flipped',
      );
    }
    expect(
      () => crypto.openSealed(Uint8List.sublistView(sealed, 0, 80), bob),
      throwsA(anything),
      reason: 'an 80-byte crypto_box_seal grant is no longer read',
    );
  });

  test('a signature verifies only for its signer and message', () {
    final alice = crypto.generateIdentity();
    final bob = crypto.generateIdentity();
    final message = Uint8List.fromList(utf8.encode('grant v1'));

    final signature = crypto.sign(message, alice);

    expect(crypto.verify(message, signature, alice.sign.publicKey), isTrue);
    expect(crypto.verify(message, signature, bob.sign.publicKey), isFalse);
    expect(
      crypto.verify(
        Uint8List.fromList(utf8.encode('grant v2')),
        signature,
        alice.sign.publicKey,
      ),
      isFalse,
    );
  });

  test('channel encryption round-trips and rejects the wrong key', () {
    final key = crypto.newChannelKey();
    final other = crypto.newChannelKey();
    final message = Uint8List.fromList(utf8.encode('hello'));
    final ad = Uint8List.fromList([1, 2, 3]);

    final sealed = crypto.encrypt(message, key, additionalData: ad);

    expect(crypto.decrypt(sealed, key, additionalData: ad), message);
    expect(
      () => crypto.decrypt(sealed, other, additionalData: ad),
      throwsA(anything),
    );
    expect(() => crypto.decrypt(sealed, key), throwsA(anything));
    final copy = crypto.channelKeyFromBytes(key.extractBytes());
    expect(crypto.decrypt(sealed, copy, additionalData: ad), message);
  });

  test('seeds rebuild the same identity', () {
    final identity = crypto.generateIdentity();

    final rebuilt = crypto.identityFromSeeds(
      Uint8List.fromList(identity.seeds),
    );

    expect(rebuilt.box.publicKey, identity.box.publicKey);
    expect(rebuilt.sign.publicKey, identity.sign.publicKey);
    expect(rebuilt.kem.publicKey, identity.kem.publicKey);
  });

  test('a signed grant verifies only for its channel, version and '
      'recipient', () {
    final granter = crypto.generateIdentity();
    final recipient = crypto.generateIdentity();
    final key = crypto.newChannelKey();
    final sealed = crypto.seal(key.extractBytes(), recipient.kem.publicKey);
    Uint8List message({int channel = 7, int version = 1, int user = 3}) =>
        crypto.grantMessage(
          channelId: channel,
          version: version,
          userId: user,
          sealedKey: sealed,
        );
    final signature = crypto.sign(message(), granter);
    final signKey = granter.sign.publicKey;

    expect(crypto.verify(message(), signature, signKey), isTrue);
    expect(crypto.openSealed(sealed, recipient), key.extractBytes());
    expect(crypto.verify(message(channel: 8), signature, signKey), isFalse);
    expect(crypto.verify(message(version: 2), signature, signKey), isFalse);
    expect(crypto.verify(message(user: 4), signature, signKey), isFalse);
    final tampered = Uint8List.fromList(sealed)..[0] ^= 1;
    expect(
      crypto.verify(
        crypto.grantMessage(
          channelId: 7,
          version: 1,
          userId: 3,
          sealedKey: tampered,
        ),
        signature,
        signKey,
      ),
      isFalse,
    );
    // Signed by someone else, claiming to be the granter.
    final forger = crypto.generateIdentity();
    expect(
      crypto.verify(message(), crypto.sign(message(), forger), signKey),
      isFalse,
    );
  });

  test('ids above 32 bits are encoded big-endian in full', () {
    final low = crypto.eventMessage(
      channelId: 1,
      eventId: 1,
      actorId: 1,
      kind: 'k',
      payload: '{}',
    );
    final high = crypto.eventMessage(
      channelId: 1 + (1 << 32),
      eventId: 1,
      actorId: 1,
      kind: 'k',
      payload: '{}',
    );
    const prefix = 'quark-chat-event-v1'.length + 1;
    expect(low.sublist(prefix, prefix + 8), [0, 0, 0, 0, 0, 0, 0, 1]);
    expect(high.sublist(prefix, prefix + 8), [0, 0, 0, 1, 0, 0, 0, 1]);
  });

  test('a message opens only under the channel and version it names', () {
    final key = crypto.newChannelKey();
    final message = Uint8List.fromList(utf8.encode('see you at six'));
    final sealed = crypto.encrypt(
      message,
      key,
      additionalData: crypto.messageAad(channelId: 7, keyVersion: 2),
    );

    expect(
      crypto.decrypt(
        sealed,
        key,
        additionalData: crypto.messageAad(channelId: 7, keyVersion: 2),
      ),
      message,
    );
    for (final (channelId, keyVersion) in [(8, 2), (7, 3)]) {
      expect(
        () => crypto.decrypt(
          sealed,
          key,
          additionalData: crypto.messageAad(
            channelId: channelId,
            keyVersion: keyVersion,
          ),
        ),
        throwsA(anything),
      );
    }
  });

  test('a reply opens only under the root it was sealed to (#4345)', () {
    final key = crypto.newChannelKey();
    final message = Uint8List.fromList(utf8.encode('in the branch'));
    final sealed = crypto.encrypt(
      message,
      key,
      additionalData: crypto.messageAad(
        channelId: 7,
        keyVersion: 2,
        rootId: 40,
      ),
    );

    expect(
      crypto.decrypt(
        sealed,
        key,
        additionalData: crypto.messageAad(
          channelId: 7,
          keyVersion: 2,
          rootId: 40,
        ),
      ),
      message,
    );
    // The Quark changing root_id moves the reply to another branch, or, with
    // none, into the channel: either way it no longer opens.
    for (final rootId in [41, null]) {
      expect(
        () => crypto.decrypt(
          sealed,
          key,
          additionalData: crypto.messageAad(
            channelId: 7,
            keyVersion: 2,
            rootId: rootId,
          ),
        ),
        throwsA(anything),
      );
    }
    final v2 = crypto.messageAad(channelId: 7, keyVersion: 2, rootId: 40);
    expect(utf8.decode(v2.sublist(0, 17)), 'quark-chat-msg-v2');
    expect(v2.sublist(18), [
      ...[0, 0, 0, 0, 0, 0, 0, 7],
      ...[0, 0, 0, 0, 0, 0, 0, 2],
      ...[0, 0, 0, 0, 0, 0, 0, 40],
    ]);
  });

  test('a reaction is padded to one length and opens only where it was '
      'made', () {
    for (final emoji in ['👍', '❤️', '👩‍👩‍👧‍👦']) {
      final padded = ChatCrypto.padReaction(emoji);
      expect(padded.length, ChatCrypto.reactionPlaintextBytes);
      expect(ChatCrypto.stripPadding(padded), emoji);
    }
    expect(() => ChatCrypto.padReaction(''), throwsFormatException);
    expect(() => ChatCrypto.padReaction('👍' * 17), throwsFormatException);

    final key = crypto.newChannelKey();
    Uint8List aad(int messageId, int userId) => crypto.reactionAad(
      channelId: 7,
      keyVersion: 1,
      messageId: messageId,
      userId: userId,
    );
    final sealed = crypto.encrypt(
      ChatCrypto.padReaction('🎉'),
      key,
      additionalData: aad(3, 2),
    );
    expect(
      ChatCrypto.stripPadding(
        crypto.decrypt(sealed, key, additionalData: aad(3, 2)),
      ),
      '🎉',
    );
    for (final (messageId, userId) in [(4, 2), (3, 5)]) {
      expect(
        () =>
            crypto.decrypt(sealed, key, additionalData: aad(messageId, userId)),
        throwsA(anything),
      );
    }
  });

  test('a poll answer is padded to the size the Quark takes and opens only '
      'on its poll and account', () {
    const question = ChatPollQuestion(
      prompt: 'Where?',
      type: ChatPollType.text,
    );
    final longest = question.encodeAnswer(
      ChatPollAnswer(text: '👩' * QuarkPollCard.maxTextLength),
    );
    final padded = ChatCrypto.padPollAnswer(longest);
    expect(padded.length, ChatCrypto.pollAnswerPlaintextBytes);
    expect(ChatCrypto.stripPadding(padded), longest);
    expect(
      () => ChatCrypto.padPollAnswer('x' * 4097),
      throwsA(isA<MessageException>()),
    );

    final key = crypto.newChannelKey();
    Uint8List aad(int messageId, int? userId) => crypto.pollAnswerAad(
      channelId: 7,
      keyVersion: 1,
      messageId: messageId,
      userId: userId,
    );
    for (final userId in [2, null]) {
      final sealed = crypto.encrypt(
        padded,
        key,
        additionalData: aad(3, userId),
      );
      // nonce || ciphertext || tag, what the Quark insists on (#3893).
      expect(sealed, hasLength(4136));
      expect(
        ChatCrypto.stripPadding(
          crypto.decrypt(sealed, key, additionalData: aad(3, userId)),
        ),
        longest,
      );
      for (final (messageId, other) in [(4, userId), (3, 5)]) {
        expect(
          () => crypto.decrypt(
            sealed,
            key,
            additionalData: aad(messageId, other),
          ),
          throwsA(anything),
        );
      }
    }
  });

  group('safety number (#2748)', () {
    ChatPublicKeys keysFromOffset(int start) => ChatPublicKeys(
      boxPublicKey: Uint8List.fromList(List.generate(32, (i) => start + i)),
      signPublicKey: Uint8List.fromList(
        List.generate(32, (i) => start + 32 + i),
      ),
      kemPublicKey: Uint8List.fromList(
        List.generate(1216, (i) => (start + 64 + i) & 0xff),
      ),
    );

    // Computed independently with Python BLAKE2b-512 over
    // "quark-chat-safety-number-v2\x00" || enc(1, offset 0) || enc(2, offset
    // 64), each enc the id then the box, sign and KEM keys (#5244).
    test('matches the fixed known-answer vector and 60-digit format', () {
      final alice = keysFromOffset(0);
      final bob = keysFromOffset(64);

      final number = crypto.safetyNumber(
        selfUserId: 1,
        selfKeys: alice,
        otherUserId: 2,
        otherKeys: bob,
      );

      expect(
        number,
        '79060 43717 36067 76082 33397 45968 64424 26711 76184 44034 50937 25314',
      );
      expect(
        RegExp(r'^(\d{5} ){11}\d{5}$').hasMatch(number),
        isTrue,
        reason: 'twelve space-separated 5-digit groups',
      );
    });

    test('is symmetric regardless of which side computes it', () {
      final alice = crypto.generateIdentity().publicKeys;
      final bob = crypto.generateIdentity().publicKeys;

      final fromAlice = crypto.safetyNumber(
        selfUserId: 10,
        selfKeys: alice,
        otherUserId: 42,
        otherKeys: bob,
      );
      final fromBob = crypto.safetyNumber(
        selfUserId: 42,
        selfKeys: bob,
        otherUserId: 10,
        otherKeys: alice,
      );
      expect(fromAlice, fromBob);

      // Equal ids break ties deterministically on key bytes.
      final tieA = crypto.safetyNumber(
        selfUserId: 5,
        selfKeys: alice,
        otherUserId: 5,
        otherKeys: bob,
      );
      final tieB = crypto.safetyNumber(
        selfUserId: 5,
        selfKeys: bob,
        otherUserId: 5,
        otherKeys: alice,
      );
      expect(tieA, tieB);
    });

    test('changes when either userId or any key byte changes', () {
      final alice = keysFromOffset(0);
      final bob = keysFromOffset(64);
      final baseline = crypto.safetyNumber(
        selfUserId: 1,
        selfKeys: alice,
        otherUserId: 2,
        otherKeys: bob,
      );

      expect(
        crypto.safetyNumber(
          selfUserId: 1,
          selfKeys: alice,
          otherUserId: 3,
          otherKeys: bob,
        ),
        isNot(baseline),
      );
      final flippedBox = ChatPublicKeys(
        boxPublicKey: Uint8List.fromList(bob.boxPublicKey)..[0] ^= 1,
        signPublicKey: bob.signPublicKey,
        kemPublicKey: bob.kemPublicKey,
      );
      expect(
        crypto.safetyNumber(
          selfUserId: 1,
          selfKeys: alice,
          otherUserId: 2,
          otherKeys: flippedBox,
        ),
        isNot(baseline),
      );
      final flippedSign = ChatPublicKeys(
        boxPublicKey: bob.boxPublicKey,
        signPublicKey: Uint8List.fromList(bob.signPublicKey)..[31] ^= 1,
        kemPublicKey: bob.kemPublicKey,
      );
      expect(
        crypto.safetyNumber(
          selfUserId: 1,
          selfKeys: alice,
          otherUserId: 2,
          otherKeys: flippedSign,
        ),
        isNot(baseline),
      );
      // A Quark swapping only the KEM key changes the number too (#5244).
      final flippedKem = ChatPublicKeys(
        boxPublicKey: bob.boxPublicKey,
        signPublicKey: bob.signPublicKey,
        kemPublicKey: Uint8List.fromList(bob.kemPublicKey!)..[1215] ^= 1,
      );
      expect(
        crypto.safetyNumber(
          selfUserId: 1,
          selfKeys: alice,
          otherUserId: 2,
          otherKeys: flippedKem,
        ),
        isNot(baseline),
      );
    });

    test('rejects public keys with wrong lengths', () {
      final valid = keysFromOffset(0);
      for (final bad in [
        ChatPublicKeys(
          boxPublicKey: Uint8List(16),
          signPublicKey: Uint8List(32),
          kemPublicKey: Uint8List(1216),
        ),
        ChatPublicKeys(
          boxPublicKey: Uint8List(32),
          signPublicKey: Uint8List(32),
        ),
      ]) {
        expect(
          () => crypto.safetyNumber(
            selfUserId: 1,
            selfKeys: valid,
            otherUserId: 2,
            otherKeys: bad,
          ),
          throwsFormatException,
        );
      }
    });
  });
}
