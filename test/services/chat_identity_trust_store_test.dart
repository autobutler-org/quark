import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/services/chat_identity_trust_store.dart';
import 'package:quark_widgets/quark_widgets.dart';

Uint8List _key(int fill) => Uint8List.fromList(List.filled(32, fill));

ChatPublicKeys _pair(int boxFill, int signFill) =>
    ChatPublicKeys(boxPublicKey: _key(boxFill), signPublicKey: _key(signFill));

void main() {
  group('ChatIdentityTrustStore (#2748)', () {
    late Map<String, String> backing;
    late String? host;
    late int? selfId;
    late DateTime clock;

    ChatIdentityTrustStore makeStore() => ChatIdentityTrustStore(
      activeHost: () => host,
      selfUserId: () => selfId,
      readStorage: (key) async => backing[key],
      writeStorage: (key, value) async => backing[key] = value,
      now: () => clock,
    );

    setUp(() {
      backing = {};
      host = 'https://home.quark.local';
      selfId = 1;
      clock = DateTime.utc(2026, 10, 1, 12);
    });

    test(
      'TOFU-pins keys on first sight and stays quiet on exact matches',
      () async {
        final store = makeStore();
        await store.ensureLoaded();
        var notifications = 0;
        store.addListener(() => notifications++);

        expect(
          await store.observeBoxKey(2, _key(0x11)),
          ChatKeyObservation.trusted,
        );
        expect(store.statusFor(2), ChatMemberTrustStatus.unverified);
        expect(store.pinFor(2)?.boxPublicKey, _key(0x11));
        expect(store.pinFor(2)?.signPublicKey, isNull);

        // Observing the matching sign key completes the pin without mismatch.
        expect(
          await store.observeSignKey(2, _key(0x22)),
          ChatKeyObservation.trusted,
        );
        expect(store.pinFor(2)?.signPublicKey, _key(0x22));

        // Repeating exact bytes returns trusted and fires no notifications.
        notifications = 0;
        expect(
          await store.observePublicKeys(2, _pair(0x11, 0x22)),
          ChatKeyObservation.trusted,
        );
        expect(notifications, 0);
        expect(store.hasMismatch(2), isFalse);
      },
    );

    test(
      'detects changed box or sign keys without overwriting the pin',
      () async {
        final store = makeStore();
        await store.ensureLoaded();
        await store.observePublicKeys(2, _pair(0x11, 0x22));

        var notifications = 0;
        store.addListener(() => notifications++);

        expect(
          await store.observeBoxKey(2, _key(0x99)),
          ChatKeyObservation.changed,
        );
        expect(notifications, 1);
        expect(store.hasMismatch(2), isTrue);
        expect(store.statusFor(2), ChatMemberTrustStatus.changed);
        expect(store.mismatchFor(2)?.wasVerified, isFalse);
        expect(store.mismatchFor(2)?.observedBoxPublicKey, _key(0x99));
        // The original pin MUST remain intact.
        expect(store.pinFor(2)?.boxPublicKey, _key(0x11));
        expect(store.pinFor(2)?.signPublicKey, _key(0x22));
        expect(store.matchesPinnedSignKey(2, _key(0x22)), isTrue);
        expect(store.matchesPinnedSignKey(2, _key(0x88)), isFalse);
      },
    );

    test(
      'markVerified replaces pin, clears mismatch, and clearVerification keeps pin',
      () async {
        final store = makeStore();
        await store.ensureLoaded();
        await store.markVerified(2, _pair(0x11, 0x22));
        expect(store.statusFor(2), ChatMemberTrustStatus.verified);
        expect(
          await store.observePublicKeys(2, _pair(0x11, 0x22)),
          ChatKeyObservation.verified,
        );

        // Key changes after being verified.
        expect(
          await store.observeSignKey(2, _key(0x77)),
          ChatKeyObservation.changed,
        );
        expect(store.mismatchFor(2)?.wasVerified, isTrue);
        expect(store.statusFor(2), ChatMemberTrustStatus.changed);
        expect(store.pinFor(2)?.signPublicKey, _key(0x22));

        // Re-verifying accepts the new keys and clears the mismatch.
        await store.markVerified(2, _pair(0x66, 0x77));
        expect(store.hasMismatch(2), isFalse);
        expect(store.statusFor(2), ChatMemberTrustStatus.verified);
        expect(store.pinFor(2)?.boxPublicKey, _key(0x66));
        expect(store.pinFor(2)?.signPublicKey, _key(0x77));

        // Clearing verification drops verified flag while keeping the pin.
        await store.clearVerification(2);
        expect(store.statusFor(2), ChatMemberTrustStatus.unverified);
        expect(store.pinFor(2)?.boxPublicKey, _key(0x66));
        expect(
          await store.observeBoxKey(2, _key(0x55)),
          ChatKeyObservation.changed,
        );
      },
    );

    test(
      'pins the KEM key grants are sealed to, and flags a swap (#5244)',
      () async {
        final store = makeStore();
        await store.ensureLoaded();
        final kem = Uint8List.fromList(List.filled(1216, 0x33));

        expect(await store.observeKemKey(2, kem), ChatKeyObservation.trusted);
        expect(store.pinFor(2)?.kemPublicKey, kem);
        expect(
          await store.observeKemKey(2, Uint8List.fromList(kem)..[0] ^= 1),
          ChatKeyObservation.changed,
        );
        expect(store.pinFor(2)?.kemPublicKey, kem);

        // A pin survives a reload with its KEM key.
        final reloaded = makeStore();
        await reloaded.ensureLoaded();
        expect(reloaded.pinFor(2)?.kemPublicKey, kem);
      },
    );

    test('a KEM key first seen for a verified pin drops the verification, '
        'since the safety number compared never covered it', () async {
      final store = makeStore();
      await store.ensureLoaded();
      await store.markVerified(3, _pair(0x11, 0x22));
      expect(store.statusFor(3), ChatMemberTrustStatus.verified);

      expect(
        await store.observeKemKey(3, Uint8List.fromList(List.filled(1216, 7))),
        ChatKeyObservation.trusted,
      );
      expect(store.statusFor(3), ChatMemberTrustStatus.unverified);

      final withKem = ChatPublicKeys(
        boxPublicKey: _key(0x11),
        signPublicKey: _key(0x22),
        kemPublicKey: Uint8List.fromList(List.filled(1216, 7)),
      );
      await store.markVerified(3, withKem);
      expect(
        await store.observePublicKeys(3, withKem),
        ChatKeyObservation.verified,
      );
    });

    test('never pins anonymous channel pseudonyms (userId <= 0)', () async {
      final store = makeStore();
      await store.ensureLoaded();

      expect(
        await store.observeBoxKey(-11, _key(0x11)),
        ChatKeyObservation.trusted,
      );
      expect(
        await store.observeBoxKey(-11, _key(0x99)),
        ChatKeyObservation.trusted,
      );
      expect(
        await store.observeSignKey(0, _key(0x22)),
        ChatKeyObservation.trusted,
      );
      expect(store.pinFor(-11), isNull);
      expect(store.hasMismatch(-11), isFalse);
      expect(store.matchesPinnedSignKey(-11, _key(0x99)), isTrue);
    });

    test('persists and isolates pins per (host, selfUserId)', () async {
      final store = makeStore();
      await store.markVerified(2, _pair(0x11, 0x22));

      // Fresh instance with the same (host, selfUserId) loads the pin.
      final reloaded = makeStore();
      await reloaded.ensureLoaded();
      expect(reloaded.statusFor(2), ChatMemberTrustStatus.verified);
      expect(reloaded.pinFor(2)?.boxPublicKey, _key(0x11));

      // Different user on the same host has its own isolated pins.
      selfId = 3;
      await reloaded.reload();
      expect(reloaded.statusFor(2), ChatMemberTrustStatus.unverified);
      expect(reloaded.pinFor(2), isNull);

      // Different host for the original user also has isolated pins.
      selfId = 1;
      host = 'https://other.quark.local';
      await reloaded.reload();
      expect(reloaded.statusFor(2), ChatMemberTrustStatus.unverified);
      expect(reloaded.pinFor(2), isNull);

      // Switching back restores the original verified pin.
      host = 'https://home.quark.local';
      await reloaded.reload();
      expect(reloaded.statusFor(2), ChatMemberTrustStatus.verified);
    });
  });
}
