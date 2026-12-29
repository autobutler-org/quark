import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:sodium/sodium_sumo.dart';

import '../support/load_sodium.dart';

/// Voice room keys and announcements (#5937), on real libsodium. `make
/// test/unit/frontend/browser` runs this file in Chrome too.
///
/// The vectors were worked out in Go, with the standard library's crypto/hkdf
/// and crypto/ed25519 and golang.org/x/crypto's BLAKE2b and XChaCha20-Poly1305:
/// channel key 00..1f, joinId f0..ff, nonce 40..57, the sender's signing seed
/// 32 bytes of 0x42, channel 7, key version 18, account 42.
void main() {
  const channelId = 7;
  const keyVersion = 18;
  const userId = 42;
  final joinedAt = DateTime.utc(2026, 12, 29, 12);
  final joinId = Uint8List.fromList(List.generate(16, (i) => 0xf0 + i));
  final vector = _bytes(
    '404142434445464748494a4b4c4d4e4f5051525354555657b4e7e99a2fef4d50206d9b69'
    'f436b0cee500746599e0e8805f4c41697853bc4e207c6aa3d7f4d329fa32c3f3615412cc'
    'ccc831341e8950b1a45d5950cb8399552109921d7ddd0caca73992c78c31e5d7d9933712'
    '5e5b505c36d130bb9556180a51488aeb94c701d9b4cf07fe0663ebb1bdc123ec1fe7b2d2'
    '218d6e4613f541afef6b773effeee680fa828fabb8aaf71ece263d4e2dc2486021d032',
  );

  late ChatCrypto crypto;
  late SecureKey channelKey;
  late ChatIdentity ada;
  late ChatIdentity mallory;

  setUpAll(() async {
    loadSodiumScript();
    crypto = await ChatCrypto.load();
    channelKey = crypto.channelKeyFromBytes(
      Uint8List.fromList(List.generate(32, (i) => i)),
    );
    ada = crypto.identityFromSeeds(Uint8List(64)..fillRange(32, 64, 0x42));
    mallory = crypto.generateIdentity();
  });

  tearDownAll(() {
    channelKey.dispose();
    ada.dispose();
    mallory.dispose();
  });

  Uint8List frameKey({
    SecureKey? key,
    int channel = channelId,
    int version = keyVersion,
    int user = userId,
    Uint8List? join,
  }) {
    final derived = crypto.roomFrameKey(
      key ?? channelKey,
      channelId: channel,
      version: version,
      userId: user,
      joinId: join ?? joinId,
    );
    try {
      return derived.extractBytes();
    } finally {
      derived.dispose();
    }
  }

  Uint8List open(
    Uint8List announcement, {
    SecureKey? key,
    int channel = channelId,
    int version = keyVersion,
    int user = userId,
    Uint8List? published,
    Uint8List? pinned,
    DateTime? now,
  }) => crypto.openRoomJoin(
    announcement,
    key ?? channelKey,
    channelId: channel,
    keyVersion: version,
    userId: user,
    signPublicKey: published ?? ada.sign.publicKey,
    pinnedSignPublicKey: pinned ?? ada.sign.publicKey,
    now: now ?? joinedAt,
  );

  Uint8List seal(ChatIdentity identity) => crypto.sealRoomJoin(
    identity,
    channelKey,
    channelId: channelId,
    keyVersion: keyVersion,
    userId: userId,
    joinId: joinId,
    joinedAt: joinedAt,
  );

  /// Seals [plaintext] as an announcement, whatever it holds.
  Uint8List sealRaw(List<int> plaintext) => crypto.encrypt(
    Uint8List.fromList(plaintext),
    channelKey,
    additionalData: Uint8List.fromList([
      ...utf8.encode('quark-chat-room-join-v1'),
      0,
      for (final id in [channelId, keyVersion, userId]) ...[
        ...List.filled(7, 0),
        id,
      ],
    ]),
  );

  /// An announcement of [body] with a signature by [ada] that is good.
  Uint8List sealSignedBody(String body) {
    final bytes = utf8.encode(body);
    final signature = crypto.sign(
      Uint8List.fromList([
        ...utf8.encode('quark-chat-room-join-v1'),
        0,
        ...List.filled(7, 0),
        channelId,
        ...List.filled(7, 0),
        userId,
        ...crypto.sodium.crypto.genericHash(message: bytes, outLen: 32),
      ]),
      ada,
    );
    return sealRaw([...signature, ...bytes]);
  }

  Matcher refuses(RoomJoinRefusal reason) => throwsA(
    isA<RoomJoinException>().having((e) => e.reason, 'reason', reason),
  );

  test('a joinId is 16 random bytes', () {
    final first = crypto.newJoinId();

    expect(first, hasLength(16));
    expect(crypto.newJoinId(), isNot(first));
  });

  test('the frame key matches the Go vector', () {
    expect(
      frameKey(),
      _bytes(
        '3c83b9bda3a97d0a413c484f41c4d89a1c5653c0661c78d7d723f222cc18b850',
      ),
    );
  });

  test('the frame key changes with everything it is derived from', () {
    final otherKey = crypto.newChannelKey();
    addTearDown(otherKey.dispose);
    final keys = [
      frameKey(),
      frameKey(key: otherKey),
      frameKey(channel: channelId + 1),
      frameKey(version: keyVersion + 1),
      frameKey(user: userId + 1),
      frameKey(join: Uint8List.fromList(joinId)..[15] ^= 1),
    ];

    expect(keys.map(base64Encode).toSet(), hasLength(keys.length));
  });

  test('a joinId of another length is refused', () {
    expect(() => frameKey(join: Uint8List(15)), throwsFormatException);
    expect(
      () => crypto.sealRoomJoin(
        ada,
        channelKey,
        channelId: channelId,
        keyVersion: keyVersion,
        userId: userId,
        joinId: Uint8List(17),
        joinedAt: joinedAt,
      ),
      throwsFormatException,
    );
  });

  test('the key index is the version modulo 16', () {
    expect([1, 15, 16, 18].map(ChatCrypto.roomKeyIndex), [1, 15, 0, 2]);
  });

  test('the Go announcement opens to its joinId', () {
    expect(open(vector), joinId);
  });

  test('a sealed announcement holds what the Go vector does', () {
    final aad = Uint8List.fromList([
      ...utf8.encode('quark-chat-room-join-v1'),
      0,
      ..._bytes('0000000000000007'),
      ..._bytes('0000000000000012'),
      ..._bytes('000000000000002a'),
    ]);
    final sealed = seal(ada);

    expect(sealed, hasLength(vector.length));
    expect(sealed.sublist(0, 24), isNot(seal(ada).sublist(0, 24)));
    expect(
      crypto.decrypt(sealed, channelKey, additionalData: aad),
      _bytes(
        '60deeceaff0f3446af991cd75baad55c77bad9a18ab9bb1a357dbc2c71579fde3685'
        '68cd82665739058037bf6b8ec83d57a34cdc710ce42d12a151a4d831d5017b226a6f'
        '696e4964223a2238504879382f5431397666342b6672372f50332b2f773d3d222c22'
        '6a6f696e65644174223a22323032362d31322d32395431323a30303a30302e303030'
        '5a227d',
      ),
    );
    expect(open(sealed), joinId);
  });

  test('an announcement opens only where it was made', () {
    final otherKey = crypto.newChannelKey();
    addTearDown(otherKey.dispose);

    expect(
      () => open(vector, channel: channelId + 1),
      refuses(RoomJoinRefusal.unreadable),
    );
    expect(
      () => open(vector, version: keyVersion + 1),
      refuses(RoomJoinRefusal.unreadable),
    );
    expect(
      () => open(vector, user: userId + 1),
      refuses(RoomJoinRefusal.unreadable),
    );
    expect(
      () => open(vector, key: otherKey),
      refuses(RoomJoinRefusal.unreadable),
    );
  });

  test('changing any byte of an announcement makes it fail', () {
    for (var i = 0; i < vector.length; i++) {
      expect(
        () => open(Uint8List.fromList(vector)..[i] ^= 1),
        refuses(RoomJoinRefusal.unreadable),
        reason: 'byte $i',
      );
    }
    for (final length in [0, 39, 40, vector.length - 1]) {
      expect(
        () => open(Uint8List.sublistView(vector, 0, length)),
        refuses(RoomJoinRefusal.unreadable),
        reason: 'cut to $length bytes',
      );
    }
  });

  test('a member cannot announce another member, or change a joinId', () {
    // Every member holds the channel key, so only the signature stops this.
    expect(() => open(seal(mallory)), refuses(RoomJoinRefusal.badSignature));

    final plaintext = [
      ...crypto.sign(Uint8List(0), ada),
      ...utf8.encode(
        '{"joinId":"${base64Encode(joinId)}",'
        '"joinedAt":"${joinedAt.toIso8601String()}"}',
      ),
    ];
    expect(
      () => open(sealRaw(plaintext)),
      refuses(RoomJoinRefusal.badSignature),
    );
  });

  test('a signer this device has not pinned has its own error', () {
    expect(
      () => open(seal(mallory), published: mallory.sign.publicKey),
      refuses(RoomJoinRefusal.notPinnedKey),
    );
  });

  test('an announcement is good for 24 hours', () {
    const day = Duration(hours: 24);
    const moment = Duration(milliseconds: 1);

    expect(open(vector, now: joinedAt.add(day)), joinId);
    expect(
      () => open(vector, now: joinedAt.add(day + moment)),
      refuses(RoomJoinRefusal.expired),
    );
    // A sender whose clock is far ahead.
    expect(
      () => open(vector, now: joinedAt.subtract(day + moment)),
      refuses(RoomJoinRefusal.expired),
    );
  });

  test('a signed body that is not an announcement is refused', () {
    const at = '"joinedAt":"2026-12-29T12:00:00.000Z"';
    for (final body in [
      '',
      'null',
      '{$at}',
      '{"joinId":7,$at}',
      '{"joinId":"not base64",$at}',
      '{"joinId":"AAAA",$at}',
      '{"joinId":"${base64Encode(joinId)}","joinedAt":"noon"}',
    ]) {
      expect(
        () => open(sealSignedBody(body)),
        refuses(RoomJoinRefusal.unreadable),
        reason: body,
      );
    }
    expect(() => open(sealRaw([1])), refuses(RoomJoinRefusal.unreadable));
  });
}

Uint8List _bytes(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);
