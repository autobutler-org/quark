import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto_pkg;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/vault_integrity.dart';

/// Pure-Dart deterministic fake [VaultIntegrityHasher] backed by SHA-256 so
/// detection logic tests run without native libsodium while keeping real
/// collision resistance across every field and domain separator.
class FakeVaultIntegrityHasher implements VaultIntegrityHasher {
  FakeVaultIntegrityHasher(this.secretLabel);

  final String secretLabel;

  @override
  Uint8List keyFingerprint() {
    final digest = crypto_pkg.sha256
        .convert(utf8.encode('fp:$secretLabel'))
        .bytes;
    return Uint8List.fromList(digest.sublist(0, 16));
  }

  @override
  Uint8List manifestMac(Uint8List body) {
    final digest = crypto_pkg.sha256.convert([
      ...utf8.encode('mac:$secretLabel:'),
      ...body,
    ]).bytes;
    return Uint8List.fromList(digest);
  }

  @override
  Uint8List hash256(Uint8List message) =>
      Uint8List.fromList(crypto_pkg.sha256.convert(message).bytes);
}

VaultCiphertext _item(int id, int fill, {int formatVersion = 1}) =>
    VaultCiphertext(
      id: id,
      ciphertext: Uint8List.fromList(List.filled(48, fill)),
      nonce: Uint8List.fromList(List.filled(24, fill)),
      formatVersion: formatVersion,
    );

void main() {
  group('VaultIntegrityPin binary encoding', () {
    test('round-trips the exact 65-byte layout including large safe ints', () {
      final fp = Uint8List.fromList(List.generate(16, (i) => i + 1));
      final head = Uint8List.fromList(List.generate(32, (i) => 255 - i));
      const counter = 9007199254740991; // 2^53 - 1
      const writtenAtMillis = 1798100000123;

      final pin = VaultIntegrityPin(
        keyFp: fp,
        counter: counter,
        headHash: head,
        writtenAtMillis: writtenAtMillis,
      );
      final encoded = pin.encode();
      expect(encoded, hasLength(65));
      expect(encoded[0], 1);
      expect(encoded.sublist(1, 17), fp);
      expect(encoded.sublist(25, 57), head);

      final decoded = VaultIntegrityPin.decode(encoded);
      expect(decoded, pin);
      expect(decoded!.counter, counter);
      expect(decoded.writtenAtMillis, writtenAtMillis);
    });

    test(
      'rejects truncated, wrong-version, zero-counter, or overflow pins',
      () {
        final valid = VaultIntegrityPin(
          keyFp: Uint8List(16),
          counter: 1,
          headHash: Uint8List(32),
          writtenAtMillis: 1000,
        ).encode();

        expect(VaultIntegrityPin.decode(Uint8List(64)), isNull);
        expect(VaultIntegrityPin.decode(Uint8List(66)), isNull);

        final wrongVersion = Uint8List.fromList(valid)..[0] = 2;
        expect(VaultIntegrityPin.decode(wrongVersion), isNull);

        final zeroCounter = Uint8List.fromList(valid)..[24] = 0;
        expect(VaultIntegrityPin.decode(zeroCounter), isNull);

        // High bits >= 0x00200000 exceed 2^53 - 1.
        final overflowCounter = Uint8List.fromList(valid)..[17] = 0x01;
        expect(VaultIntegrityPin.decode(overflowCounter), isNull);
      },
    );
  });

  group('pure Dart detection logic (with fakes)', () {
    late FakeVaultIntegrityHasher hasher;
    final t1 = DateTime.utc(2026, 12, 1, 10, 0).millisecondsSinceEpoch;
    final t2 = DateTime.utc(2026, 12, 15, 14, 30).millisecondsSinceEpoch;
    final t3 = DateTime.utc(2026, 12, 24, 9, 15).millisecondsSinceEpoch;

    setUp(() {
      hasher = FakeVaultIntegrityHasher('vault-key-a');
    });

    test(
      'new device / reinstalled phone: pre-manifest vault needs bootstrap',
      () {
        final result = verifyVaultIntegrity(
          hasher: hasher,
          state: VaultIntegrityState(
            counter: 0,
            manifest: null,
            items: [_item(10, 1)],
          ),
          pin: null,
        );
        expect(result, isA<VaultIntegrityNeedsBootstrap>());
      },
    );

    test(
      'new device / reinstalled phone: clean first sync verifies and pins under TOFU',
      () {
        final items = [_item(500, 1), _item(12, 2)];
        final manifest = VaultIntegrityCodec.buildManifest(
          hasher: hasher,
          counter: 7,
          writtenAtMillis: t2,
          items: items,
        );
        expect(manifest.rawBytes, hasLength(92 + 40 * 2));
        // Entries are canonically sorted ascending by id.
        expect(manifest.entries.map((e) => e.id).toList(), [12, 500]);

        final result = verifyVaultIntegrity(
          hasher: hasher,
          state: VaultIntegrityState(
            counter: 7,
            manifest: manifest.rawBytes,
            items: items,
          ),
          pin: null,
        );

        expect(result, isA<VaultIntegrityVerified>());
        final verified = result as VaultIntegrityVerified;
        expect(verified.isFirstSync, isTrue);
        expect(verified.nextPin, manifest.toPin());
      },
    );

    test(
      'new device / reinstalled phone: catches swap and drop immediately on first sync',
      () {
        final a = _item(101, 1);
        final b = _item(202, 2);
        final manifest = VaultIntegrityCodec.buildManifest(
          hasher: hasher,
          counter: 1,
          writtenAtMillis: t1,
          items: [a, b],
        );

        // Swap ciphertexts between IDs 101 and 202.
        final swapped = [
          VaultCiphertext(id: 101, ciphertext: b.ciphertext, nonce: b.nonce),
          VaultCiphertext(id: 202, ciphertext: a.ciphertext, nonce: a.nonce),
        ];
        final swapResult = verifyVaultIntegrity(
          hasher: hasher,
          state: VaultIntegrityState(
            counter: 1,
            manifest: manifest.rawBytes,
            items: swapped,
          ),
          pin: null,
        );
        expect(swapResult, isA<VaultIntegrityAlert>());
        final swapAlert = swapResult as VaultIntegrityAlert;
        expect(swapAlert.kind, VaultIntegrityProblemKind.tampered);
        expect(swapAlert.alteredItemIds, {101, 202});
        expect(swapAlert.missingCount, 0);

        // Drop item 202.
        final dropResult = verifyVaultIntegrity(
          hasher: hasher,
          state: VaultIntegrityState(
            counter: 1,
            manifest: manifest.rawBytes,
            items: [a],
          ),
          pin: null,
        );
        expect(dropResult, isA<VaultIntegrityAlert>());
        final dropAlert = dropResult as VaultIntegrityAlert;
        expect(dropAlert.kind, VaultIntegrityProblemKind.tampered);
        expect(dropAlert.missingCount, 1);
        expect(dropAlert.alteredItemIds, isEmpty);
      },
    );

    test(
      'second device: higher counter advances pin smoothly with no warning',
      () {
        final v1 = VaultIntegrityCodec.buildManifest(
          hasher: hasher,
          counter: 5,
          writtenAtMillis: t1,
          items: [_item(1, 1)],
        );
        final v2Items = [_item(1, 1), _item(999999999999, 2)];
        final v2 = VaultIntegrityCodec.buildManifest(
          hasher: hasher,
          counter: 15,
          writtenAtMillis: t3,
          items: v2Items,
        );

        final result = verifyVaultIntegrity(
          hasher: hasher,
          state: VaultIntegrityState(
            counter: 15,
            manifest: v2.rawBytes,
            items: v2Items,
          ),
          pin: v1.toPin(),
        );

        expect(result, isA<VaultIntegrityVerified>());
        final verified = result as VaultIntegrityVerified;
        expect(verified.isFirstSync, isFalse);
        expect(verified.nextPin.counter, 15);
        expect(verified.nextPin.headHash, v2.headHash);
      },
    );

    test('same counter and identical headHash verifies cleanly', () {
      final items = [_item(1, 1)];
      final v1 = VaultIntegrityCodec.buildManifest(
        hasher: hasher,
        counter: 5,
        writtenAtMillis: t1,
        items: items,
      );

      final result = verifyVaultIntegrity(
        hasher: hasher,
        state: VaultIntegrityState(
          counter: 5,
          manifest: v1.rawBytes,
          items: items,
        ),
        pin: v1.toPin(),
      );

      expect(result, isA<VaultIntegrityVerified>());
      expect((result as VaultIntegrityVerified).nextPin, v1.toPin());
    });

    test(
      'whole-vault rollback and backup restore: flags rollback with authenticated date and allows explicit adoption',
      () {
        final olderItems = [_item(1, 1)];
        final olderManifest = VaultIntegrityCodec.buildManifest(
          hasher: hasher,
          counter: 4,
          writtenAtMillis: t1,
          items: olderItems,
        );

        final newerItems = [_item(1, 2), _item(2, 3)];
        final newerManifest = VaultIntegrityCodec.buildManifest(
          hasher: hasher,
          counter: 9,
          writtenAtMillis: t3,
          items: newerItems,
        );
        final localPin = newerManifest.toPin();

        // Server serves the older backup snapshot (counter 4 < pin 9).
        final result = verifyVaultIntegrity(
          hasher: hasher,
          state: VaultIntegrityState(
            counter: 4,
            manifest: olderManifest.rawBytes,
            items: olderItems,
          ),
          pin: localPin,
        );

        expect(result, isA<VaultIntegrityAlert>());
        final alert = result as VaultIntegrityAlert;
        expect(alert.kind, VaultIntegrityProblemKind.rollback);
        expect(alert.manifestStripped, isFalse);
        expect(alert.servedCounter, 4);
        expect(alert.pinnedCounter, 9);
        expect(
          alert.servedWrittenAt,
          DateTime.fromMillisecondsSinceEpoch(t1, isUtc: true),
        );
        expect(alert.candidatePin, olderManifest.toPin());

        // After the user explicitly confirms "Keep this version", adopting
        // candidatePin makes subsequent syncs at counter 4 verify cleanly.
        final afterAccept = verifyVaultIntegrity(
          hasher: hasher,
          state: VaultIntegrityState(
            counter: 4,
            manifest: olderManifest.rawBytes,
            items: olderItems,
          ),
          pin: alert.candidatePin,
        );
        expect(afterAccept, isA<VaultIntegrityVerified>());
      },
    );

    test(
      'stripped manifest on a pinned device flags rollback with manifestStripped',
      () {
        final newerManifest = VaultIntegrityCodec.buildManifest(
          hasher: hasher,
          counter: 5,
          writtenAtMillis: t2,
          items: [_item(1, 1)],
        );

        final result = verifyVaultIntegrity(
          hasher: hasher,
          state: VaultIntegrityState(
            counter: 0,
            manifest: null,
            items: [_item(1, 1)],
          ),
          pin: newerManifest.toPin(),
        );

        expect(result, isA<VaultIntegrityAlert>());
        final alert = result as VaultIntegrityAlert;
        expect(alert.kind, VaultIntegrityProblemKind.rollback);
        expect(alert.manifestStripped, isTrue);
        expect(alert.candidatePin, isNull);
      },
    );

    test(
      'tampered item hidden inside an older counter is caught as tampering, not restore',
      () {
        final olderManifest = VaultIntegrityCodec.buildManifest(
          hasher: hasher,
          counter: 2,
          writtenAtMillis: t1,
          items: [_item(1, 1), _item(2, 2)],
        );
        final newerManifest = VaultIntegrityCodec.buildManifest(
          hasher: hasher,
          counter: 6,
          writtenAtMillis: t3,
          items: [_item(1, 1), _item(2, 3)],
        );

        // Server replays counter 2's manifest but drops item 2.
        final result = verifyVaultIntegrity(
          hasher: hasher,
          state: VaultIntegrityState(
            counter: 2,
            manifest: olderManifest.rawBytes,
            items: [_item(1, 1)],
          ),
          pin: newerManifest.toPin(),
        );

        expect(result, isA<VaultIntegrityAlert>());
        final alert = result as VaultIntegrityAlert;
        expect(alert.kind, VaultIntegrityProblemKind.tampered);
        expect(alert.missingCount, 1);
      },
    );

    test(
      'single-item rollback, extra item, and duplicate item ID are caught as tampering',
      () {
        final oldItem1 = _item(1, 1);
        final newItem1 = _item(1, 9);
        final item2 = _item(2, 2);
        final manifest = VaultIntegrityCodec.buildManifest(
          hasher: hasher,
          counter: 3,
          writtenAtMillis: t2,
          items: [newItem1, item2],
        );

        // Single-item rollback: server serves oldItem1 under counter 3's manifest.
        final singleRollback = verifyVaultIntegrity(
          hasher: hasher,
          state: VaultIntegrityState(
            counter: 3,
            manifest: manifest.rawBytes,
            items: [oldItem1, item2],
          ),
          pin: manifest.toPin(),
        );
        expect(singleRollback, isA<VaultIntegrityAlert>());
        expect(
          (singleRollback as VaultIntegrityAlert).kind,
          VaultIntegrityProblemKind.tampered,
        );
        expect(singleRollback.alteredItemIds, {1});

        // Extra item added by server.
        final extra = verifyVaultIntegrity(
          hasher: hasher,
          state: VaultIntegrityState(
            counter: 3,
            manifest: manifest.rawBytes,
            items: [newItem1, item2, _item(3, 7)],
          ),
          pin: manifest.toPin(),
        );
        expect(extra, isA<VaultIntegrityAlert>());
        expect((extra as VaultIntegrityAlert).unexpectedItemIds, {3});
        expect(extra.affectedItemIds, {3});

        // Duplicate row for an existing item ID.
        final duplicate = verifyVaultIntegrity(
          hasher: hasher,
          state: VaultIntegrityState(
            counter: 3,
            manifest: manifest.rawBytes,
            items: [newItem1, newItem1, item2],
          ),
          pin: manifest.toPin(),
        );
        expect(duplicate, isA<VaultIntegrityAlert>());
        expect((duplicate as VaultIntegrityAlert).unexpectedItemIds, {1});
      },
    );

    test('same-counter fork with different headHash flags fork', () {
      final branchAItems = [_item(1, 1)];
      final branchBItems = [_item(1, 2)];
      final manifestA = VaultIntegrityCodec.buildManifest(
        hasher: hasher,
        counter: 6,
        writtenAtMillis: t2,
        items: branchAItems,
      );
      final manifestB = VaultIntegrityCodec.buildManifest(
        hasher: hasher,
        counter: 6,
        writtenAtMillis: t3,
        items: branchBItems,
      );

      final result = verifyVaultIntegrity(
        hasher: hasher,
        state: VaultIntegrityState(
          counter: 6,
          manifest: manifestB.rawBytes,
          items: branchBItems,
        ),
        pin: manifestA.toPin(),
      );

      expect(result, isA<VaultIntegrityAlert>());
      final alert = result as VaultIntegrityAlert;
      expect(alert.kind, VaultIntegrityProblemKind.fork);
      expect(alert.candidatePin, manifestB.toPin());
    });

    test(
      'different vault key (Start over on another device) flags replaced',
      () {
        final oldHasher = FakeVaultIntegrityHasher('vault-key-old');
        final newHasher = FakeVaultIntegrityHasher('vault-key-new');

        final oldManifest = VaultIntegrityCodec.buildManifest(
          hasher: oldHasher,
          counter: 8,
          writtenAtMillis: t1,
          items: [_item(1, 1)],
        );
        final newItems = [_item(55, 4)];
        final newManifest = VaultIntegrityCodec.buildManifest(
          hasher: newHasher,
          counter: 1,
          writtenAtMillis: t3,
          items: newItems,
        );

        final result = verifyVaultIntegrity(
          hasher: newHasher,
          state: VaultIntegrityState(
            counter: 1,
            manifest: newManifest.rawBytes,
            items: newItems,
          ),
          pin: oldManifest.toPin(),
        );

        expect(result, isA<VaultIntegrityAlert>());
        final alert = result as VaultIntegrityAlert;
        expect(alert.kind, VaultIntegrityProblemKind.replaced);
        expect(alert.manifestStripped, isFalse);
        expect(alert.candidatePin, newManifest.toPin());

        // Also flags replaced if the new vault has no manifest yet.
        final preManifestReplaced = verifyVaultIntegrity(
          hasher: newHasher,
          state: VaultIntegrityState(
            counter: 0,
            manifest: null,
            items: newItems,
          ),
          pin: oldManifest.toPin(),
        );
        expect(preManifestReplaced, isA<VaultIntegrityAlert>());
        expect(
          (preManifestReplaced as VaultIntegrityAlert).kind,
          VaultIntegrityProblemKind.replaced,
        );
        expect(preManifestReplaced.manifestStripped, isTrue);
      },
    );

    test(
      'rejects bad MAC, wrong keyFp, counter 0, unsorted/duplicate IDs, and plaintext counter mismatch',
      () {
        final items = [_item(1, 1), _item(2, 2)];
        final valid = VaultIntegrityCodec.buildManifest(
          hasher: hasher,
          counter: 3,
          writtenAtMillis: t2,
          items: items,
        );

        // Flipped bit in MAC.
        final badMac = Uint8List.fromList(valid.rawBytes);
        badMac[badMac.length - 1] ^= 0x01;
        expect(
          VaultIntegrityCodec.parseAndVerify(hasher: hasher, bytes: badMac),
          isNull,
        );

        // Flipped bit in header.
        final badHeader = Uint8List.fromList(valid.rawBytes);
        badHeader[0] ^= 0x01;
        expect(
          VaultIntegrityCodec.parseAndVerify(hasher: hasher, bytes: badHeader),
          isNull,
        );

        // Manifest from a different vault key fails verification.
        final otherHasher = FakeVaultIntegrityHasher('other-key');
        expect(
          VaultIntegrityCodec.parseAndVerify(
            hasher: otherHasher,
            bytes: valid.rawBytes,
          ),
          isNull,
        );

        // Server plaintext counter disagrees with counter inside MAC.
        final mismatchCounter = verifyVaultIntegrity(
          hasher: hasher,
          state: VaultIntegrityState(
            counter: 4,
            manifest: valid.rawBytes,
            items: items,
          ),
          pin: null,
        );
        expect(mismatchCounter, isA<VaultIntegrityAlert>());
        expect(
          (mismatchCounter as VaultIntegrityAlert).kind,
          VaultIntegrityProblemKind.tampered,
        );
        expect(mismatchCounter.badManifest, isTrue);

        // Forge a syntactically invalid manifest with counter 0 and valid MAC.
        final zeroCounterBody = Uint8List.fromList(
          valid.rawBytes.sublist(0, valid.rawBytes.length - 32),
        );
        VaultIntegrityCodec.writeBe64(
          ByteData.sublistView(zeroCounterBody),
          40,
          0,
        );
        final zeroCounterManifest = Uint8List.fromList([
          ...zeroCounterBody,
          ...hasher.manifestMac(zeroCounterBody),
        ]);
        expect(
          VaultIntegrityCodec.parseAndVerify(
            hasher: hasher,
            bytes: zeroCounterManifest,
          ),
          isNull,
        );

        // Forge unsorted IDs (2 before 1) with a valid MAC.
        final unsortedBody = Uint8List.fromList(
          valid.rawBytes.sublist(0, valid.rawBytes.length - 32),
        );
        final entry0 = unsortedBody.sublist(60, 100);
        final entry1 = unsortedBody.sublist(100, 140);
        unsortedBody.setRange(60, 100, entry1);
        unsortedBody.setRange(100, 140, entry0);
        final unsortedManifest = Uint8List.fromList([
          ...unsortedBody,
          ...hasher.manifestMac(unsortedBody),
        ]);
        expect(
          VaultIntegrityCodec.parseAndVerify(
            hasher: hasher,
            bytes: unsortedManifest,
          ),
          isNull,
        );
      },
    );
  });

  group('libsodium AccountCryptoVaultIntegrityHasher', () {
    late AccountCrypto crypto;

    setUpAll(() async => crypto = await AccountCrypto.load());

    test('computes real keyed BLAKE2b manifests and verifies end to end', () {
      final keyA = crypto.generateVaultKey();
      final keyB = crypto.generateVaultKey();
      addTearDown(keyA.dispose);
      addTearDown(keyB.dispose);

      final hasherA = AccountCryptoVaultIntegrityHasher(crypto, keyA);
      final hasherB = AccountCryptoVaultIntegrityHasher(crypto, keyB);

      expect(hasherA.keyFingerprint(), crypto.vaultKeyFingerprint(keyA));

      final items = [_item(42, 7), _item(9007199254740000, 9)];
      final manifest = VaultIntegrityCodec.buildManifest(
        hasher: hasherA,
        counter: 1,
        writtenAtMillis: 1798100000000,
        items: items,
      );

      expect(
        VaultIntegrityCodec.parseAndVerify(
          hasher: hasherA,
          bytes: manifest.rawBytes,
        )?.headHash,
        manifest.headHash,
      );
      expect(
        VaultIntegrityCodec.parseAndVerify(
          hasher: hasherB,
          bytes: manifest.rawBytes,
        ),
        isNull,
      );

      final ok = verifyVaultIntegrity(
        hasher: hasherA,
        state: VaultIntegrityState(
          counter: 1,
          manifest: manifest.rawBytes,
          items: items,
        ),
        pin: null,
      );
      expect(ok, isA<VaultIntegrityVerified>());

      final corruptAlert = verifyVaultIntegrity(
        hasher: hasherA,
        state: VaultIntegrityState(
          counter: 1,
          manifest: manifest.rawBytes,
          items: items,
        ),
        pinResult: const VaultIntegrityPinCorrupt(),
      );
      expect(
        corruptAlert,
        isA<VaultIntegrityAlert>().having(
          (a) => a.kind,
          'kind',
          VaultIntegrityProblemKind.pinCorrupt,
        ),
      );

      final storageAlert = verifyVaultIntegrity(
        hasher: hasherA,
        state: VaultIntegrityState(
          counter: 1,
          manifest: manifest.rawBytes,
          items: items,
        ),
        pinResult: const VaultIntegrityPinStorageError(),
      );
      expect(
        storageAlert,
        isA<VaultIntegrityAlert>().having(
          (a) => a.kind,
          'kind',
          VaultIntegrityProblemKind.pinStorageError,
        ),
      );

      expect(
        VaultIntegrityCodec.verifyUnkeyedState(
          hash256: hasherA.hash256,
          expectedKeyFp: hasherA.keyFingerprint(),
          state: VaultIntegrityState(
            counter: 1,
            manifest: manifest.rawBytes,
            items: items,
          ),
          pinResult: const VaultIntegrityPinCorrupt(),
        ),
        isFalse,
      );
      expect(
        VaultIntegrityCodec.verifyUnkeyedState(
          hash256: hasherA.hash256,
          expectedKeyFp: hasherA.keyFingerprint(),
          state: VaultIntegrityState(
            counter: 1,
            manifest: manifest.rawBytes,
            items: items,
          ),
          pinResult: const VaultIntegrityPinStorageError(),
        ),
        isFalse,
      );
    });
  });
}
