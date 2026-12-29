import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:quark/models/account_keys.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/recovery_phrase.dart';
import 'package:sodium/sodium_sumo.dart';

/// Every cryptographic operation chat needs, on libsodium (#2416).
///
/// Native builds link libsodium through the `sodium` package's build hook; web
/// loads `web/sodium.js`, the sumo build, because Argon2id (`crypto_pwhash`) is
/// sumo-only there. The Quark never runs any of this: it stores what [wrap]
/// produces and hands it back.
///
/// - Identity: [generateIdentity], [wrap] and [unwrap], [channelIdentity]
///   for an anonymous channel (#2949), and for the split
///   wraps [deriveAuthKeys], [deriveRecoveryKeys], [wrapWithKey] and
///   [unwrapWithKey] (#2430). [generateRecoveryPhrase] makes the phrase.
/// - Key grants (#2417): [seal] and [openSealed] to a member's X-Wing key
///   (#5244), and [sign] and [verify] for Ed25519.
/// - Messages (#2418): [newChannelKey], [channelKeyFromBytes], [encrypt] and
///   [decrypt], XChaCha20-Poly1305 with a random nonce, bound to
///   [messageAad], which binds a side conversation's reply to its root too.
/// - Reactions (#2426): the same [encrypt] and [decrypt] over [padReaction],
///   bound to [reactionAad].
/// - Poll answers (#3894): the same over [padPollAnswer], bound to
///   [pollAnswerAad].
/// - Attachments (#2425): [newAttachmentKey], [newAttachmentNoncePrefix],
///   [sealAttachment] and [openAttachment]. Each file has its own key. The
///   plaintext is split into [attachmentChunkBytes] chunks, and each chunk
///   is sealed under a nonce of the file's prefix plus the chunk index, so
///   a reordered or truncated ciphertext fails to open.
/// - Voice rooms (#5937): [newJoinId], [roomFrameKey] and [roomKeyIndex] for
///   the sound, and [sealRoomJoin] and [openRoomJoin] for the announcement
///   that says whose stream it is.
class ChatCrypto {
  /// Wraps an initialized libsodium.
  ChatCrypto(this.sodium) : account = AccountCrypto(sodium);

  /// The libsodium instance everything here runs on.
  final SodiumSumo sodium;

  /// The account key derivation and wrapping chat's identity wraps run on,
  /// shared with the vault (#3457).
  final AccountCrypto account;

  /// Loads libsodium once for the life of the app ([AccountCrypto.load]).
  static Future<ChatCrypto> load() async =>
      ChatCrypto((await AccountCrypto.load()).sodium);

  Aead get _aead => sodium.crypto.aeadXChaCha20Poly1305IETF;

  /// The domain-separation string of a sealed grant's key and additional
  /// data (#5244).
  static const _grantContext = 'quark-chat-grant-v2';

  /// The length of every sealed grant: an X-Wing ciphertext (1120 bytes), the
  /// 32-byte channel key and XChaCha20-Poly1305's 16-byte tag. The Quark
  /// refuses any other length.
  static const sealedKeyBytes = 1120 + 32 + 16;

  /// A new identity from fresh random seeds.
  ChatIdentity generateIdentity() => _identityFromSeeds(
    sodium.secureRandom(sodium.crypto.box.seedBytes),
    sodium.secureRandom(sodium.crypto.sign.seedBytes),
  );

  /// Rebuilds an identity from [ChatIdentity.seeds], the form the native cache
  /// keeps.
  ChatIdentity identityFromSeeds(Uint8List seeds) {
    final boxSeedBytes = sodium.crypto.box.seedBytes;
    if (seeds.length != boxSeedBytes + sodium.crypto.sign.seedBytes) {
      throw const FormatException('chat identity seeds have the wrong length');
    }
    return _identityFromSeeds(
      sodium.secureCopy(Uint8List.sublistView(seeds, 0, boxSeedBytes)),
      sodium.secureCopy(Uint8List.sublistView(seeds, boxSeedBytes)),
    );
  }

  /// The identity [account] goes by in anonymous channel [channelId] (#2949),
  /// so nothing it seals or signs there matches its account keys. Both seeds
  /// are HKDF-SHA256 expands, keyed on the channel id, of one extract over
  /// [account]'s seeds, so every device holding the account derives the
  /// same keys and nothing new is stored. Channel ids are never reused. The
  /// caller disposes the result.
  ChatIdentity channelIdentity(ChatIdentity account, int channelId) {
    final hkdf = sodium.crypto.kdfHkdfSha256;
    final prk = hkdf.extract(ikm: account.seeds);
    try {
      return _identityFromSeeds(
        hkdf.expand(
          masterKey: prk,
          context: 'quark-chat-anon-box-v1:$channelId',
          outLen: sodium.crypto.box.seedBytes,
        ),
        hkdf.expand(
          masterKey: prk,
          context: 'quark-chat-anon-sign-v1:$channelId',
          outLen: sodium.crypto.sign.seedBytes,
        ),
      );
    } finally {
      prk.dispose();
    }
  }

  /// Builds an identity from its two seeds. The X-Wing seed is an HKDF-SHA256
  /// expand of the box seed (#5244), so the 64 wrapped bytes stay as they
  /// were and the recovery phrase restores the KEM key with the rest.
  ChatIdentity _identityFromSeeds(SecureKey boxSeed, SecureKey signSeed) {
    final hkdf = sodium.crypto.kdfHkdfSha256;
    final prk = hkdf.extract(ikm: boxSeed.extractBytes());
    final kemSeed = hkdf.expand(
      masterKey: prk,
      context: 'quark-chat-kem-v1',
      outLen: sodium.crypto.kem.seedBytes,
    );
    try {
      return ChatIdentity(
        box: sodium.crypto.box.seedKeyPair(boxSeed),
        sign: sodium.crypto.sign.seedKeyPair(signSeed),
        kem: sodium.crypto.kem.seedKeyPair(kemSeed),
        seeds: Uint8List.fromList([
          ...boxSeed.extractBytes(),
          ...signSeed.extractBytes(),
        ]),
      );
    } finally {
      prk.dispose();
      kemSeed.dispose();
      boxSeed.dispose();
      signSeed.dispose();
    }
  }

  /// [AccountCrypto.deriveAuthKeys]: the Quark's `authKey` and the chat
  /// identity's password wrap key. The caller disposes the result.
  AuthKeys deriveAuthKeys(String password, Uint8List salt, KdfParams params) =>
      account.deriveAuthKeys(password, salt, params);

  /// [AccountCrypto.deriveRecoveryKeys]: the Quark's `recoveryKey` and the
  /// chat identity's phrase wrap key. The caller disposes the result.
  AuthKeys deriveRecoveryKeys(
    String phrase,
    Uint8List salt,
    KdfParams params,
  ) => account.deriveRecoveryKeys(phrase, salt, params);

  /// A new recovery phrase: [recoveryPhraseWords] words of [recoveryWords]
  /// joined by hyphens, the Quark's own format. The list has 256 words, so
  /// each random byte picks one with no bias: 16 words, 128 bits (#2783).
  String generateRecoveryPhrase() => [
    for (final byte in sodium.randombytes.buf(recoveryPhraseWords))
      recoveryWords[byte],
  ].join('-');

  /// Encrypts [identity]'s seeds under Argon2id([secret], a fresh salt)
  /// ([AccountCrypto.wrap]).
  WrappedSecret wrap(ChatIdentity identity, String secret, KdfParams params) =>
      account.wrap(identity.seeds, secret, params);

  /// Encrypts [identity]'s seeds directly under [key]
  /// ([AccountCrypto.wrapWithKey]). The caller disposes [key].
  WrappedSecret wrapWithKey(
    ChatIdentity identity,
    SecureKey key,
    Uint8List salt,
  ) => account.wrapWithKey(identity.seeds, key, salt);

  /// Opens what [wrap] produced.
  ///
  /// A wrong [secret] throws a [MessageException] carrying [wrongSecret], so
  /// [Errors.message] shows it as written.
  ChatIdentity unwrap(
    WrappedSecret wrapped,
    String secret,
    KdfParams params, {
    String wrongSecret = Errors.chatKeysWrongPassword,
  }) => identityFromSeeds(
    account.unwrap(wrapped, secret, params, wrongSecret: wrongSecret),
  );

  /// Opens what [wrapWithKey] produced. A wrong [key] throws a
  /// [MessageException] carrying [wrongSecret]. The caller disposes [key].
  ChatIdentity unwrapWithKey(
    WrappedSecret wrapped,
    SecureKey key, {
    String wrongSecret = Errors.chatKeysWrongPassword,
  }) => identityFromSeeds(
    account.unwrapWithKey(wrapped, key, wrongSecret: wrongSecret),
  );

  /// Seals [channelKey] so only the holder of [kemPublicKey]'s secret half
  /// can open it: a key grant (#2417), post-quantum since #5244.
  ///
  /// `ct || XChaCha20-Poly1305(k, nonce 0, aad "quark-chat-grant-v2", key)`,
  /// where `(ct, ss)` is a fresh X-Wing encapsulation to [kemPublicKey] and
  /// `k = HKDF-Expand(ss, "quark-chat-grant-v2", 32)`. Every grant
  /// encapsulates afresh, so each `k` encrypts exactly one message, and the
  /// fixed nonce never repeats under a key.
  Uint8List seal(Uint8List channelKey, Uint8List kemPublicKey) {
    final (:ciphertext, :sharedSecret) = sodium.crypto.kem.enc(
      publicKey: kemPublicKey,
    );
    final key = _grantKey(sharedSecret);
    try {
      return Uint8List.fromList([
        ...ciphertext,
        ..._aead.encrypt(
          message: channelKey,
          additionalData: _grantAad,
          nonce: _grantNonce,
          key: key,
        ),
      ]);
    } finally {
      key.dispose();
    }
  }

  /// Opens a [seal]ed grant addressed to [identity]. Throws when it was
  /// sealed to anyone else, is the wrong length, or was tampered with.
  Uint8List openSealed(Uint8List sealed, ChatIdentity identity) {
    final kem = sodium.crypto.kem;
    if (sealed.length != sealedKeyBytes) {
      throw const FormatException('a sealed grant has the wrong length');
    }
    final sharedSecret = kem.dec(
      ciphertext: Uint8List.sublistView(sealed, 0, kem.ciphertextBytes),
      secretKey: identity.kem.secretKey,
    );
    final key = _grantKey(sharedSecret);
    try {
      return _aead.decrypt(
        cipherText: Uint8List.sublistView(sealed, kem.ciphertextBytes),
        additionalData: _grantAad,
        nonce: _grantNonce,
        key: key,
      );
    } finally {
      key.dispose();
    }
  }

  /// The grant's XChaCha20-Poly1305 key from an X-Wing shared secret, which
  /// is already uniformly random, so it is HKDF's pseudorandom key as it is.
  /// Disposes [sharedSecret].
  SecureKey _grantKey(SecureKey sharedSecret) {
    try {
      return sodium.crypto.kdfHkdfSha256.expand(
        masterKey: sharedSecret,
        context: _grantContext,
        outLen: _aead.keyBytes,
      );
    } finally {
      sharedSecret.dispose();
    }
  }

  Uint8List get _grantAad => Uint8List.fromList(utf8.encode(_grantContext));

  Uint8List get _grantNonce => Uint8List(_aead.nonceBytes);

  /// A detached Ed25519 signature over [message] by [identity].
  Uint8List sign(Uint8List message, ChatIdentity identity) => sodium.crypto.sign
      .detached(message: message, secretKey: identity.sign.secretKey);

  /// Whether [signature] is [signPublicKey]'s signature over [message].
  bool verify(Uint8List message, Uint8List signature, Uint8List signPublicKey) {
    if (signature.length != sodium.crypto.sign.bytes ||
        signPublicKey.length != sodium.crypto.sign.publicKeyBytes) {
      return false;
    }
    return sodium.crypto.sign.verifyDetached(
      message: message,
      signature: signature,
      publicKey: signPublicKey,
    );
  }

  /// A deterministic 60-digit safety number shared by two accounts (#2748),
  /// formatted as twelve space-separated 5-digit groups.
  ///
  /// Both sides pass their own and the other member's account id and published
  /// public keys; the two `(userId, boxPublicKey, signPublicKey, kemPublicKey)`
  /// tuples are
  /// ordered canonically (ascending by `userId`, breaking ties by key bytes) so
  /// both sides always derive the exact same string.
  ///
  /// Construction: BLAKE2b-512 over
  /// `"quark-chat-safety-number-v2" 0x00 || enc(first) || enc(second)`, where
  /// `enc(u) = be64(u.userId) || u.boxPublicKey || u.signPublicKey ||
  /// u.kemPublicKey`. The KEM key is covered since #5244, so the Quark can't
  /// swap the key grants are sealed to unnoticed. Keys without one are a
  /// [FormatException]. Each of
  /// the 12 groups reads 5 consecutive digest bytes as an unsigned 40-bit
  /// big-endian integer modulo 100,000, zero-padded to 5 digits.
  String safetyNumber({
    required int selfUserId,
    required ChatPublicKeys selfKeys,
    required int otherUserId,
    required ChatPublicKeys otherKeys,
  }) {
    _checkPublicKeys(selfKeys);
    _checkPublicKeys(otherKeys);
    final selfFirst =
        _compareIdentityTuple(selfUserId, selfKeys, otherUserId, otherKeys) <=
        0;
    final firstId = selfFirst ? selfUserId : otherUserId;
    final firstKeys = selfFirst ? selfKeys : otherKeys;
    final secondId = selfFirst ? otherUserId : selfUserId;
    final secondKeys = selfFirst ? otherKeys : selfKeys;

    final payload = Uint8List.fromList([
      ...utf8.encode('quark-chat-safety-number-v2'),
      0,
      ..._be64(firstId),
      ...firstKeys.boxPublicKey,
      ...firstKeys.signPublicKey,
      ...firstKeys.kemPublicKey!,
      ..._be64(secondId),
      ...secondKeys.boxPublicKey,
      ...secondKeys.signPublicKey,
      ...secondKeys.kemPublicKey!,
    ]);
    final digest = sodium.crypto.genericHash(message: payload, outLen: 64);
    final groups = <String>[];
    for (var i = 0; i < 12; i++) {
      var chunk = 0;
      for (var j = 0; j < 5; j++) {
        chunk = chunk * 256 + digest[i * 5 + j];
      }
      groups.add((chunk % 100000).toString().padLeft(5, '0'));
    }
    return groups.join(' ');
  }

  void _checkPublicKeys(ChatPublicKeys keys) {
    if (keys.boxPublicKey.length != sodium.crypto.box.publicKeyBytes ||
        keys.signPublicKey.length != sodium.crypto.sign.publicKeyBytes ||
        keys.kemPublicKey?.length != sodium.crypto.kem.publicKeyBytes) {
      throw const FormatException('chat public keys have the wrong length');
    }
  }

  static int _compareIdentityTuple(
    int aId,
    ChatPublicKeys aKeys,
    int bId,
    ChatPublicKeys bKeys,
  ) {
    final idCmp = aId.compareTo(bId);
    if (idCmp != 0) return idCmp;
    final boxCmp = _compareBytes(aKeys.boxPublicKey, bKeys.boxPublicKey);
    if (boxCmp != 0) return boxCmp;
    final signCmp = _compareBytes(aKeys.signPublicKey, bKeys.signPublicKey);
    if (signCmp != 0) return signCmp;
    return _compareBytes(aKeys.kemPublicKey!, bKeys.kemPublicKey!);
  }

  static int _compareBytes(Uint8List a, Uint8List b) {
    final len = _smaller(a.length, b.length);
    for (var i = 0; i < len; i++) {
      final diff = a[i] - b[i];
      if (diff != 0) return diff;
    }
    return a.length - b.length;
  }

  /// The bytes a key grant's signature covers (#2417):
  ///
  /// `"quark-chat-grant-v2" 0x00 || be64(channelId) || be64(version) ||
  /// be64(userId) || BLAKE2b-256(sealedKey)`
  ///
  /// Binding the recipient and version means a grant can't be replayed to
  /// someone else or as another version.
  Uint8List grantMessage({
    required int channelId,
    required int version,
    required int userId,
    required Uint8List sealedKey,
  }) => Uint8List.fromList([
    ...utf8.encode(_grantContext),
    0,
    ..._be64(channelId),
    ..._be64(version),
    ..._be64(userId),
    ...sodium.crypto.genericHash(message: sealedKey, outLen: 32),
  ]);

  /// The bytes a channel event's signature covers (#2417):
  ///
  /// `"quark-chat-event-v1" 0x00 || be64(channelId) || be64(eventId) ||
  /// be64(actorId) || kind 0x00 || payload`, the payload exactly as the Quark
  /// stored it.
  Uint8List eventMessage({
    required int channelId,
    required int eventId,
    required int actorId,
    required String kind,
    required String payload,
  }) => Uint8List.fromList([
    ...utf8.encode('quark-chat-event-v1'),
    0,
    ..._be64(channelId),
    ..._be64(eventId),
    ..._be64(actorId),
    ...utf8.encode(kind),
    0,
    ...utf8.encode(payload),
  ]);

  /// The additional data a message's ciphertext is bound to (#2418):
  ///
  /// `"quark-chat-msg-v1" 0x00 || be64(channelId) || be64(keyVersion)`
  ///
  /// A reply in a side conversation (#4345), with [rootId] set, is bound to
  /// its root as well:
  ///
  /// `"quark-chat-msg-v2" 0x00 || be64(channelId) || be64(keyVersion) ||
  /// be64(rootId)`
  ///
  /// Pass it to both [encrypt] and [decrypt], so the Quark can't move a
  /// message to another channel, relabel its key version, or move a reply to
  /// another branch or into the channel without it failing to open. An edit
  /// of a reply passes the same [rootId] again.
  Uint8List messageAad({
    required int channelId,
    required int keyVersion,
    int? rootId,
  }) => Uint8List.fromList([
    ...utf8.encode(rootId == null ? 'quark-chat-msg-v1' : 'quark-chat-msg-v2'),
    0,
    ..._be64(channelId),
    ..._be64(keyVersion),
    if (rootId != null) ..._be64(rootId),
  ]);

  /// The additional data a channel resource's ciphertext is bound to (#5538):
  ///
  /// `"quark-chat-resource-v1" 0x00 || be64(channelId) || be64(keyVersion)`
  Uint8List resourceAad({required int channelId, required int keyVersion}) =>
      Uint8List.fromList([
        ...utf8.encode('quark-chat-resource-v1'),
        0,
        ..._be64(channelId),
        ..._be64(keyVersion),
      ]);

  /// The bytes a channel resource's Ed25519 signature covers (#5537, #5538):
  ///
  /// `"quark-chat-resource-v1" 0x00 || be64(channelId) || be64(keyVersion) ||
  /// nonce || BLAKE2b-256(ciphertext)`
  Uint8List resourceSignMessage({
    required int channelId,
    required int keyVersion,
    required Uint8List nonce,
    required Uint8List ciphertext,
  }) => Uint8List.fromList([
    ...utf8.encode('quark-chat-resource-v1'),
    0,
    ..._be64(channelId),
    ..._be64(keyVersion),
    ...nonce,
    ...sodium.crypto.genericHash(message: ciphertext, outLen: 32),
  ]);

  /// Encrypts a channel resource reference [plaintext] under [key] with a
  /// fresh 24-byte random nonce and [resourceAad], returning `(nonce,
  /// ciphertext)` separately as `POST /chat/channels/{id}/resources` takes
  /// them (#5538).
  ({Uint8List nonce, Uint8List ciphertext}) encryptResource(
    Uint8List plaintext,
    SecureKey key, {
    required int channelId,
    required int keyVersion,
  }) {
    final nonce = sodium.randombytes.buf(_aead.nonceBytes);
    return (
      nonce: nonce,
      ciphertext: _aead.encrypt(
        message: plaintext,
        nonce: nonce,
        key: key,
        additionalData: resourceAad(
          channelId: channelId,
          keyVersion: keyVersion,
        ),
      ),
    );
  }

  /// Opens what [encryptResource] produced under [key] (#5538).
  Uint8List decryptResource({
    required Uint8List ciphertext,
    required Uint8List nonce,
    required SecureKey key,
    required int channelId,
    required int keyVersion,
  }) {
    if (nonce.length != _aead.nonceBytes || ciphertext.length <= _aead.aBytes) {
      throw const FormatException('resource ciphertext or nonce is malformed');
    }
    return _aead.decrypt(
      cipherText: ciphertext,
      nonce: nonce,
      key: key,
      additionalData: resourceAad(channelId: channelId, keyVersion: keyVersion),
    );
  }

  /// The additional data a reaction's ciphertext is bound to (#2426):
  ///
  /// `"quark-chat-reaction-v1" 0x00 || be64(channelId) || be64(keyVersion) ||
  /// be64(messageId) || be64(userId)`
  ///
  /// So the Quark can't move a reaction to another message or pin it on
  /// another account. Reactions go with the account that made them, so the
  /// user id is never cleared the way a deleted author's is.
  Uint8List reactionAad({
    required int channelId,
    required int keyVersion,
    required int messageId,
    required int userId,
  }) => Uint8List.fromList([
    ...utf8.encode('quark-chat-reaction-v1'),
    0,
    ..._be64(channelId),
    ..._be64(keyVersion),
    ..._be64(messageId),
    ..._be64(userId),
  ]);

  /// The additional data a poll answer's ciphertext is bound to (#3894):
  ///
  /// `"quark-chat-poll-answer-v1" 0x00 || be64(channelId) || be64(keyVersion)
  /// || be64(messageId) [|| be64(userId)]`
  ///
  /// So the Quark can't move an answer to another poll or channel. [userId]
  /// is the account that answered, and is left out on an anonymous poll,
  /// whose readers don't know whose answer they are opening; on any other
  /// poll it stops the Quark pinning an answer on another account.
  Uint8List pollAnswerAad({
    required int channelId,
    required int keyVersion,
    required int messageId,
    int? userId,
  }) => Uint8List.fromList([
    ...utf8.encode('quark-chat-poll-answer-v1'),
    0,
    ..._be64(channelId),
    ..._be64(keyVersion),
    ..._be64(messageId),
    if (userId != null) ..._be64(userId),
  ]);

  /// How long every poll answer's plaintext is, so its ciphertext is the
  /// 4136 bytes the Quark insists on and says nothing of what was chosen.
  static const pollAnswerPlaintextBytes = 4 << 10;

  /// [json], an answer's plaintext, in UTF-8 zero-padded to
  /// [pollAnswerPlaintextBytes]. Throws a [MessageException] for one that
  /// doesn't fit.
  static Uint8List padPollAnswer(String json) {
    final bytes = utf8.encode(json);
    if (bytes.length > pollAnswerPlaintextBytes) {
      throw const MessageException(Errors.chatPollAnswerTooLong);
    }
    return Uint8List(pollAnswerPlaintextBytes)..setAll(0, bytes);
  }

  /// How long every reaction's plaintext is, so the ciphertext's length
  /// doesn't tell the Quark which emoji it is.
  static const reactionPlaintextBytes = 64;

  /// [emoji] in UTF-8, zero-padded to [reactionPlaintextBytes]. Throws a
  /// [FormatException] for one that doesn't fit, or is empty.
  static Uint8List padReaction(String emoji) {
    final bytes = utf8.encode(emoji);
    if (bytes.isEmpty || bytes.length > reactionPlaintextBytes) {
      throw const FormatException('a reaction must be 1 to 64 bytes');
    }
    return Uint8List(reactionPlaintextBytes)..setAll(0, bytes);
  }

  /// What [padReaction] or [padPollAnswer] padded, with the zeros dropped.
  static String stripPadding(Uint8List padded) {
    final end = padded.indexOf(0);
    return utf8.decode(
      end < 0 ? padded : Uint8List.sublistView(padded, 0, end),
    );
  }

  /// Big-endian 64 bits without `ByteData.setInt64`, which the web lacks, in
  /// two's complement as Go's `uint64(n)` writes it. Ids are below 2^53 in
  /// magnitude; a pseudonym (#2949) is negative, so the high half rounds
  /// down, which `~/` (toward zero) alone does not.
  static List<int> _be64(int value) {
    final low = value % 0x100000000;
    final high =
        (value ~/ 0x100000000 - (value < 0 && low != 0 ? 1 : 0)) % 0x100000000;
    return [
      for (final part in [high, low])
        for (var shift = 24; shift >= 0; shift -= 8) (part >> shift) & 0xff,
    ];
  }

  /// A new random channel key for [encrypt]. The caller disposes it.
  SecureKey newChannelKey() => _aead.keygen();

  /// A channel key from the bytes a key grant carried. The caller disposes it.
  SecureKey channelKeyFromBytes(Uint8List bytes) {
    if (bytes.length != _aead.keyBytes) {
      throw const FormatException('a channel key has the wrong length');
    }
    return sodium.secureCopy(bytes);
  }

  /// The length of the random key a device keeps for its search index.
  static const searchDeviceKeyBytes = 32;

  /// The key this device's chat search index is sealed under (#2429): keyed
  /// BLAKE2b of [identity]'s seeds under [deviceKey]. It takes both, so the
  /// file stays shut while chat is locked, and deleting [deviceKey] makes it
  /// unreadable for good. The caller disposes it.
  SecureKey searchIndexKey(ChatIdentity identity, Uint8List deviceKey) {
    final secret = sodium.secureCopy(deviceKey);
    final message = Uint8List.fromList([
      ...utf8.encode('quark-chat-search-key-v1\u0000'),
      ...identity.seeds,
    ]);
    final derived = sodium.crypto.genericHash(
      message: message,
      key: secret,
      outLen: _aead.keyBytes,
    );
    try {
      return sodium.secureCopy(derived);
    } finally {
      secret.dispose();
      message.fillRange(0, message.length, 0);
      derived.fillRange(0, derived.length, 0);
    }
  }

  /// XChaCha20-Poly1305 under [key] with a random nonce: returns
  /// `nonce || ciphertext`. [additionalData] is authenticated, not encrypted.
  Uint8List encrypt(
    Uint8List message,
    SecureKey key, {
    Uint8List? additionalData,
  }) {
    final nonce = sodium.randombytes.buf(_aead.nonceBytes);
    return Uint8List.fromList([
      ...nonce,
      ..._aead.encrypt(
        message: message,
        nonce: nonce,
        key: key,
        additionalData: additionalData,
      ),
    ]);
  }

  /// Opens what [encrypt] produced. Throws [SodiumException] for a wrong key,
  /// wrong [additionalData] or tampered bytes.
  Uint8List decrypt(
    Uint8List sealed,
    SecureKey key, {
    Uint8List? additionalData,
  }) {
    final nonceBytes = _aead.nonceBytes;
    if (sealed.length < nonceBytes + _aead.aBytes) {
      throw const FormatException('ciphertext is too short');
    }
    return _aead.decrypt(
      cipherText: Uint8List.sublistView(sealed, nonceBytes),
      nonce: Uint8List.sublistView(sealed, 0, nonceBytes),
      key: key,
      additionalData: additionalData,
    );
  }

  /// Plaintext bytes in one attachment chunk (#2425). The last chunk is
  /// shorter when the file's size is not a multiple of this.
  static const attachmentChunkBytes = 64 * 1024;

  /// Random bytes that start every chunk nonce of one file. The remaining
  /// 8 bytes of the 24-byte nonce are the chunk index, big-endian.
  static const attachmentNoncePrefixBytes = 16;

  /// A new file key. The caller disposes it. It belongs in the message
  /// ciphertext, next to [newAttachmentNoncePrefix], and never on the Quark.
  SecureKey newAttachmentKey() => _aead.keygen();

  /// The nonce prefix for one file. Store it with the file key.
  Uint8List newAttachmentNoncePrefix() =>
      sodium.randombytes.buf(attachmentNoncePrefixBytes);

  /// Seals [input], which is exactly [totalBytes] long, as a sequence of
  /// chunks (#2425).
  ///
  /// Each yielded piece is one sealed chunk: the ciphertext and its tag, with
  /// no nonce in front. The nonce is [noncePrefix] followed by the chunk
  /// index, and the additional data binds the domain, that index and
  /// [totalBytes]. A listener can forward each piece as it arrives; nothing
  /// here holds more than one chunk.
  ///
  /// An empty file yields nothing. A stream that ends early or runs long
  /// throws [FormatException]. [key] and [noncePrefix] have to stay alive
  /// until the stream finishes.
  Stream<Uint8List> sealAttachment({
    required SecureKey key,
    required Uint8List noncePrefix,
    required Stream<List<int>> input,
    required int totalBytes,
  }) async* {
    _checkAttachmentHeader(noncePrefix, totalBytes);
    if (totalBytes == 0) {
      await for (final piece in input) {
        if (piece.isNotEmpty) {
          throw const FormatException('attachment is longer than it claims');
        }
      }
      return;
    }

    final buffer = Uint8List(attachmentChunkBytes);
    var filled = 0;
    var remaining = totalBytes;
    var index = 0;
    await for (final piece in input) {
      var offset = 0;
      while (offset < piece.length) {
        if (remaining == 0) {
          throw const FormatException('attachment is longer than it claims');
        }
        final room = attachmentChunkBytes - filled;
        final take = _smaller(piece.length - offset, _smaller(room, remaining));
        buffer.setRange(filled, filled + take, piece, offset);
        filled += take;
        offset += take;
        remaining -= take;
        if (filled == attachmentChunkBytes || remaining == 0) {
          yield _sealAttachmentChunk(
            key,
            noncePrefix,
            index,
            totalBytes,
            Uint8List.sublistView(buffer, 0, filled),
          );
          buffer.fillRange(0, filled, 0);
          filled = 0;
          index++;
        }
      }
    }
    if (remaining != 0) {
      throw const FormatException('attachment truncated');
    }
  }

  /// Opens what [sealAttachment] produced for the same [key], [noncePrefix]
  /// and [totalBytes].
  ///
  /// [totalBytes] is the size from the decrypted message, so a file the Quark
  /// shortened fails here even when every delivered chunk's tag is valid.
  /// A chunk moved to another index fails its tag ([SodiumException], the
  /// same as [decrypt]). The plaintext comes out one chunk at a time.
  Stream<Uint8List> openAttachment({
    required SecureKey key,
    required Uint8List noncePrefix,
    required Stream<List<int>> input,
    required int totalBytes,
  }) async* {
    _checkAttachmentHeader(noncePrefix, totalBytes);
    final chunkCount = totalBytes == 0
        ? 0
        : (totalBytes + attachmentChunkBytes - 1) ~/ attachmentChunkBytes;
    final window = Uint8List(attachmentChunkBytes + _aead.aBytes);
    var filled = 0;
    var index = 0;
    await for (final piece in input) {
      var offset = 0;
      while (offset < piece.length) {
        if (index == chunkCount) {
          throw const FormatException('attachment is longer than it claims');
        }
        final plainLen = _attachmentPlainLength(index, chunkCount, totalBytes);
        final sealedLen = plainLen + _aead.aBytes;
        final take = _smaller(piece.length - offset, sealedLen - filled);
        window.setRange(filled, filled + take, piece, offset);
        filled += take;
        offset += take;
        if (filled == sealedLen) {
          yield _openAttachmentChunk(
            key,
            noncePrefix,
            index,
            totalBytes,
            Uint8List.sublistView(window, 0, sealedLen),
          );
          filled = 0;
          index++;
        }
      }
    }
    if (index != chunkCount || filled != 0) {
      throw const FormatException('attachment truncated');
    }
  }

  void _checkAttachmentHeader(Uint8List noncePrefix, int totalBytes) {
    if (noncePrefix.length != attachmentNoncePrefixBytes) {
      throw const FormatException('an attachment nonce prefix is 16 bytes');
    }
    if (totalBytes < 0) {
      throw const FormatException('an attachment size is negative');
    }
  }

  int _attachmentPlainLength(int index, int chunkCount, int totalBytes) {
    if (index == chunkCount - 1) {
      final earlier = index * attachmentChunkBytes;
      return totalBytes - earlier;
    }
    return attachmentChunkBytes;
  }

  Uint8List _attachmentNonce(Uint8List noncePrefix, int index) =>
      Uint8List.fromList([...noncePrefix, ..._be64(index)]);

  /// `"quark-chat-file-v1" 0x00 || be64(index) || be64(totalBytes)`.
  Uint8List _attachmentAad(int index, int totalBytes) => Uint8List.fromList([
    ...utf8.encode('quark-chat-file-v1'),
    0,
    ..._be64(index),
    ..._be64(totalBytes),
  ]);

  Uint8List _sealAttachmentChunk(
    SecureKey key,
    Uint8List noncePrefix,
    int index,
    int totalBytes,
    Uint8List plain,
  ) => _aead.encrypt(
    message: plain,
    nonce: _attachmentNonce(noncePrefix, index),
    key: key,
    additionalData: _attachmentAad(index, totalBytes),
  );

  Uint8List _openAttachmentChunk(
    SecureKey key,
    Uint8List noncePrefix,
    int index,
    int totalBytes,
    Uint8List sealed,
  ) => _aead.decrypt(
    cipherText: sealed,
    nonce: _attachmentNonce(noncePrefix, index),
    key: key,
    additionalData: _attachmentAad(index, totalBytes),
  );

  /// The length of a `joinId`.
  static const joinIdBytes = 16;

  /// The oldest announcement [openRoomJoin] accepts, which bounds how old a
  /// recording the Quark replays into a room can be.
  static const roomJoinMaxAge = Duration(hours: 24);

  static const _roomJoinContext = 'quark-chat-room-join-v1';

  /// A new random `joinId` for one stay in a voice room (#5937). Never reuse
  /// one, on rejoining included: two streams under one [roomFrameKey] could
  /// repeat a nonce.
  Uint8List newJoinId() => sodium.randombytes.buf(joinIdBytes);

  /// The key index a frame under key [version] names, 0 to 15 (#5937).
  static int roomKeyIndex(int version) => version % 16;

  /// The 32-byte key [userId]'s sound is encrypted under while they are in
  /// the voice room of channel [channelId] as [joinId] (#5937):
  ///
  /// `HKDF-SHA256(channelKey, info = "quark-chat-room-v1" 0x00 ||
  /// be64(channelId) || be64(version) || be64(userId) || joinId)`
  ///
  /// [channelKey] is the channel's key at [version]. The caller disposes the
  /// result.
  SecureKey roomFrameKey(
    SecureKey channelKey, {
    required int channelId,
    required int version,
    required int userId,
    required Uint8List joinId,
  }) {
    _checkJoinId(joinId);
    final hkdf = sodium.crypto.kdfHkdfSha256;
    // `hkdf.expand` takes its info as text, and this one is binary. Expanding
    // to one block is HMAC-SHA256(prk, info || 0x01) (RFC 5869, 2.3), and
    // `extract` is HMAC-SHA256 keyed on its salt.
    final block = Uint8List.fromList([
      ...utf8.encode('quark-chat-room-v1'),
      0,
      ..._be64(channelId),
      ..._be64(version),
      ..._be64(userId),
      ...joinId,
      1,
    ]);
    final prk = channelKey.runUnlockedSync((ikm) => hkdf.extract(ikm: ikm));
    try {
      return prk.runUnlockedSync(
        (salt) => hkdf.extract(salt: salt, ikm: block),
      );
    } finally {
      prk.dispose();
    }
  }

  /// Announces that [userId], signing as [identity], is in the voice room of
  /// channel [channelId] as [joinId] (#5937), so the others know whose stream
  /// it is:
  ///
  /// ```text
  /// body         = JSON {joinId, joinedAt}
  /// signature    = Ed25519("quark-chat-room-join-v1" 0x00 || be64(channelId) || be64(userId) || BLAKE2b-256(body))
  /// announcement = nonce || XChaCha20-Poly1305(channelKey, signature || body,
  ///                        aad = "quark-chat-room-join-v1" 0x00 || be64(channelId) || be64(keyVersion) || be64(userId))
  /// ```
  ///
  /// In the body, `joinId` is base64 and `joinedAt` ISO 8601 in UTC.
  /// [keyVersion] is [channelKey]'s version, and travels beside the
  /// announcement as a message's does.
  Uint8List sealRoomJoin(
    ChatIdentity identity,
    SecureKey channelKey, {
    required int channelId,
    required int keyVersion,
    required int userId,
    required Uint8List joinId,
    required DateTime joinedAt,
  }) {
    _checkJoinId(joinId);
    final body = utf8.encode(
      jsonEncode({
        'joinId': base64Encode(joinId),
        'joinedAt': joinedAt.toUtc().toIso8601String(),
      }),
    );
    final signature = sign(_roomJoinMessage(channelId, userId, body), identity);
    return encrypt(
      Uint8List.fromList([...signature, ...body]),
      channelKey,
      additionalData: _roomJoinAad(channelId, keyVersion, userId),
    );
  }

  /// Opens what [sealRoomJoin] produced and returns its verified `joinId`, or
  /// throws a [RoomJoinException] saying why not.
  ///
  /// [signPublicKey] is the key the Quark publishes for [userId], and
  /// [pinnedSignPublicKey] the one this device has pinned for them. [now] is
  /// the current time unless a test passes another. An announcement dated
  /// more than [roomJoinMaxAge] ahead is refused as an old one is, or a wrong
  /// clock would make it good for longer.
  Uint8List openRoomJoin(
    Uint8List announcement,
    SecureKey channelKey, {
    required int channelId,
    required int keyVersion,
    required int userId,
    required Uint8List signPublicKey,
    required Uint8List pinnedSignPublicKey,
    DateTime? now,
  }) {
    final Uint8List plaintext;
    try {
      plaintext = decrypt(
        announcement,
        channelKey,
        additionalData: _roomJoinAad(channelId, keyVersion, userId),
      );
    } on SodiumException {
      throw const RoomJoinException(RoomJoinRefusal.unreadable);
    } on FormatException {
      throw const RoomJoinException(RoomJoinRefusal.unreadable);
    }
    final signatureBytes = sodium.crypto.sign.bytes;
    if (plaintext.length < signatureBytes) {
      throw const RoomJoinException(RoomJoinRefusal.unreadable);
    }
    final body = Uint8List.sublistView(plaintext, signatureBytes);
    if (!verify(
      _roomJoinMessage(channelId, userId, body),
      Uint8List.sublistView(plaintext, 0, signatureBytes),
      signPublicKey,
    )) {
      throw const RoomJoinException(RoomJoinRefusal.badSignature);
    }
    if (_compareBytes(signPublicKey, pinnedSignPublicKey) != 0) {
      throw const RoomJoinException(RoomJoinRefusal.notPinnedKey);
    }
    final (:joinId, :joinedAt) = _readRoomJoin(body);
    if ((now ?? DateTime.now()).difference(joinedAt).abs() > roomJoinMaxAge) {
      throw const RoomJoinException(RoomJoinRefusal.expired);
    }
    return joinId;
  }

  static ({Uint8List joinId, DateTime joinedAt}) _readRoomJoin(Uint8List body) {
    try {
      if (jsonDecode(utf8.decode(body)) case {
        'joinId': final String joinId,
        'joinedAt': final String joinedAt,
      }) {
        final id = base64Decode(joinId);
        _checkJoinId(id);
        return (joinId: id, joinedAt: DateTime.parse(joinedAt));
      }
    } on FormatException {
      // Refused below, with a body of another shape.
    }
    throw const RoomJoinException(RoomJoinRefusal.unreadable);
  }

  static void _checkJoinId(Uint8List joinId) {
    if (joinId.length != joinIdBytes) {
      throw const FormatException('a joinId is 16 bytes');
    }
  }

  Uint8List _roomJoinMessage(int channelId, int userId, Uint8List body) =>
      Uint8List.fromList([
        ...utf8.encode(_roomJoinContext),
        0,
        ..._be64(channelId),
        ..._be64(userId),
        ...sodium.crypto.genericHash(message: body, outLen: 32),
      ]);

  Uint8List _roomJoinAad(int channelId, int keyVersion, int userId) =>
      Uint8List.fromList([
        ...utf8.encode(_roomJoinContext),
        0,
        ..._be64(channelId),
        ..._be64(keyVersion),
        ..._be64(userId),
      ]);
}

int _smaller(int a, int b) => a < b ? a : b;

/// Why [ChatCrypto.openRoomJoin] refused an announcement (#5937).
enum RoomJoinRefusal {
  /// It does not decrypt under this channel, key version and account, or what
  /// it holds is not an announcement.
  unreadable,

  /// The account's published key did not sign it.
  badSignature,

  /// The account's published key signed it, and this device has pinned
  /// another.
  notPinnedKey,

  /// It is dated more than [ChatCrypto.roomJoinMaxAge] from now.
  expired,
}

/// Thrown by [ChatCrypto.openRoomJoin] for an announcement whose stream must
/// not be played (#5937).
class RoomJoinException implements Exception {
  /// Refuses an announcement for [reason].
  const RoomJoinException(this.reason);

  /// Why it was refused.
  final RoomJoinRefusal reason;

  @override
  String toString() => 'RoomJoinException: ${reason.name}';
}

/// A user's unlocked chat identity (#2416): an X-Wing keypair key grants are
/// sealed to (#5244), an X25519 keypair published beside it, and an Ed25519
/// keypair for signatures.
///
/// Holds secret keys. [dispose] it when the identity is locked.
class ChatIdentity {
  /// Builds an identity from its keypairs and the seeds they came from.
  ChatIdentity({
    required this.box,
    required this.sign,
    required this.kem,
    required this.seeds,
  });

  /// X25519: what key grants were sealed to before #5244.
  final KeyPair box;

  /// X-Wing (X25519 + ML-KEM-768): what key grants are sealed to (#5244).
  final KeyPair kem;

  /// Ed25519: what key grants and system events are signed with.
  final KeyPair sign;

  /// The box seed followed by the sign seed, 64 bytes: what [ChatCrypto.wrap]
  /// encrypts and the native cache stores.
  final Uint8List seeds;

  /// The public halves, as the Quark publishes them.
  ChatPublicKeys get publicKeys => ChatPublicKeys(
    boxPublicKey: box.publicKey,
    signPublicKey: sign.publicKey,
    kemPublicKey: kem.publicKey,
  );

  /// Frees the secret keys and zeroes the seeds.
  void dispose() {
    box.dispose();
    sign.dispose();
    kem.dispose();
    seeds.fillRange(0, seeds.length, 0);
  }
}
