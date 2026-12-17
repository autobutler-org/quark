// cspell:ignore COPD SQHG JNKJ EFGH IJKL MNOP identityutil
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/pairing_link.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/services/account_crypto.dart';

void main() {
  group('server identity helpers (#4873)', () {
    test('matches Go identityutil.FingerprintOf for the zero-seed key', () async {
      final sodium = (await AccountCrypto.load()).sodium;
      final seed = sodium.secureCopy(Uint8List(sodium.crypto.sign.seedBytes));
      addTearDown(seed.dispose);
      final pair = sodium.crypto.sign.seedKeyPair(seed);
      addTearDown(pair.dispose);

      // Cross-language test vector from pkg/util/identityutil/identity_test.go.
      expect(quarkIdOf(pair.publicKey), 'COPD-SQHG-JNKJ-C4RA');
      expect(
        quarkIdFromPublicKeyBase64(base64Encode(pair.publicKey)),
        'COPD-SQHG-JNKJ-C4RA',
      );
    });

    test('rejects invalid public key lengths and encodings', () {
      expect(() => quarkIdOf(Uint8List(31)), throwsArgumentError);
      expect(decodeIdentityPublicKey(null), isNull);
      expect(decodeIdentityPublicKey(''), isNull);
      expect(decodeIdentityPublicKey('not-base64!!!'), isNull);
      expect(decodeIdentityPublicKey(base64Encode(Uint8List(16))), isNull);
      expect(quarkIdFromPublicKeyBase64('not-base64'), isNull);
    });

    test('normalizes and validates Quark IDs', () {
      expect(normalizeQuarkId(' copd-sqhg-jnkj-c4ra '), 'COPD-SQHG-JNKJ-C4RA');
      expect(normalizeQuarkId('ABCD-EFGH-IJKL-MNOP'), 'ABCD-EFGH-IJKL-MNOP');
      // Base32 excludes 0, 1, 8, 9.
      expect(normalizeQuarkId('0000-1111-8888-9999'), isNull);
      expect(normalizeQuarkId('ABCD-EFGH-IJKL'), isNull);
      expect(normalizeQuarkId(''), isNull);
      expect(normalizeQuarkId(null), isNull);
    });

    test(
      'builds signed message with context prefix and base64url challenge',
      () {
        final challenge = Uint8List.fromList(List.generate(16, (i) => i + 1));
        final message = signedIdentityMessage(challenge);
        final prefix = utf8.encode('quark-server-identity-v1\n');

        expect(message.sublist(0, prefix.length), prefix);
        expect(message.sublist(prefix.length), challenge);

        final encoded = encodeIdentityChallenge(challenge);
        expect(encoded, isNot(contains('=')));
        expect(encoded, isNot(contains('+')));
        expect(encoded, isNot(contains('/')));
        expect(base64Url.decode(base64Url.normalize(encoded)), challenge);
      },
    );
  });

  group('PairingLink (#4873)', () {
    test('parses full and schemeless pairing links', () {
      expect(
        PairingLink.tryParse(
          'https://quark.local/connect?id=copd-sqhg-jnkj-c4ra',
        ),
        const PairingLink(
          address: 'https://quark.local',
          quarkId: 'COPD-SQHG-JNKJ-C4RA',
        ),
      );
      expect(
        PairingLink.tryParse(
          '  http://192.168.1.20:8080/connect?id=COPD-SQHG-JNKJ-C4RA  ',
        ),
        const PairingLink(
          address: 'http://192.168.1.20:8080',
          quarkId: 'COPD-SQHG-JNKJ-C4RA',
        ),
      );
      expect(
        PairingLink.tryParse('quark.local/connect?id=COPD-SQHG-JNKJ-C4RA'),
        const PairingLink(
          address: 'https://quark.local',
          quarkId: 'COPD-SQHG-JNKJ-C4RA',
        ),
      );
      expect(
        PairingLink.tryParse(
          'https://quark.local:443/connect?id=COPD-SQHG-JNKJ-C4RA',
        ),
        const PairingLink(
          address: 'https://quark.local',
          quarkId: 'COPD-SQHG-JNKJ-C4RA',
        ),
      );
    });

    test('parses routed /connect?id=... on web and native', () {
      expect(
        PairingLink.tryParseRoute(
          Uri.parse('/connect?id=COPD-SQHG-JNKJ-C4RA'),
          isWeb: true,
        ),
        const PairingLink(address: '/', quarkId: 'COPD-SQHG-JNKJ-C4RA'),
      );
      expect(
        PairingLink.tryParseRoute(
          Uri.parse('/connect?id=COPD-SQHG-JNKJ-C4RA'),
          isWeb: false,
        ),
        isNull,
        reason: 'relative route has no host off web',
      );
      expect(
        PairingLink.tryParseRoute(
          Uri.parse('https://den.local/connect?id=COPD-SQHG-JNKJ-C4RA'),
          isWeb: false,
        ),
        const PairingLink(
          address: 'https://den.local',
          quarkId: 'COPD-SQHG-JNKJ-C4RA',
        ),
      );
    });

    test('distinguishes broken pairing links from plain host addresses', () {
      expect(
        PairingLink.looksLikePairingLink('https://quark.local/connect?id=bad'),
        isTrue,
      );
      expect(
        PairingLink.tryParse('https://quark.local/connect?id=bad'),
        isNull,
      );
      expect(
        PairingLink.looksLikePairingLink('https://quark.local/connect'),
        isTrue,
      );
      expect(PairingLink.tryParse('https://quark.local/connect'), isNull);
      expect(
        PairingLink.tryParse(
          'ftp://quark.local/connect?id=COPD-SQHG-JNKJ-C4RA',
        ),
        isNull,
      );

      expect(PairingLink.looksLikePairingLink('https://quark.local'), isFalse);
      expect(PairingLink.looksLikePairingLink('quark.local'), isFalse);
      expect(PairingLink.looksLikePairingLink('192.168.1.10'), isFalse);
    });
  });
}
