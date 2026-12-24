import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/vault_item.dart';

void main() {
  group('matchMode (#3207)', () {
    test('an entry with no match mode reads as baseDomain and stores none', () {
      final data = VaultItemData.fromJson({
        'kind': 'entry',
        'name': 'GitHub',
        'url': 'https://github.com/login',
      });

      expect(data.matchMode, VaultMatchMode.baseDomain);
      expect(data.toJson().containsKey('matchMode'), isFalse);
    });

    test('every mode round-trips through the plaintext', () {
      for (final mode in VaultMatchMode.values) {
        final data = VaultItemData(
          kind: VaultItemKind.entry,
          name: 'GitHub',
          matchMode: mode,
        );

        expect(VaultItemData.decode(data.encode()).matchMode, mode);
      }
    });

    test('an unknown or malformed mode reads as baseDomain', () {
      for (final stored in <Object?>['exact', 42, null, '']) {
        final data = VaultItemData.fromJson({
          'kind': 'entry',
          'name': 'GitHub',
          'matchMode': stored,
        });

        expect(data.matchMode, VaultMatchMode.baseDomain, reason: '$stored');
      }
    });

    test('the stored names are the ones the browser extension reads', () {
      expect(VaultMatchMode.values.map((m) => m.name), [
        'baseDomain',
        'host',
        'origin',
        'startsWith',
        'never',
      ]);
    });
  });

  group('VaultPasskey (#3206)', () {
    const sample = VaultPasskey(
      rpId: 'example.com',
      rpName: 'Example Inc.',
      credentialId: 'credential-id-1',
      userHandle: 'user-handle-1',
      userName: 'alice@example.com',
      userDisplayName: 'Alice Example',
      privateKey: 'private-key-der-bytes',
      algorithm: -7,
      signCount: 0,
      createdAt: '2026-04-01T12:00:00Z',
      backupEligible: true,
      backupState: true,
    );

    test('round-trips every passkey field through Plaintext Layout 1 JSON', () {
      final entry = VaultItemData(
        kind: VaultItemKind.entry,
        name: 'Example',
        url: 'https://example.com',
        username: 'alice@example.com',
        passkey: sample,
      );

      final decoded = VaultItemData.decode(entry.encode());
      expect(decoded.hasPasskey, isTrue);
      expect(decoded.passkey, sample);
      expect(decoded.passkey.hashCode, sample.hashCode);
    });

    test('omits passkey key when null for backward compatibility', () {
      const entry = VaultItemData(kind: VaultItemKind.entry, name: 'Login');
      expect(entry.hasPasskey, isFalse);
      expect(entry.toJson().containsKey('passkey'), isFalse);
    });

    test('applies defaults for optional passkey fields', () {
      final parsed = VaultPasskey.fromJson({
        'rpId': 'example.com',
        'credentialId': 'cred-1',
        'userHandle': 'user-1',
        'privateKey': 'secret-key',
        'algorithm': -8,
        'createdAt': '2026-04-01T12:00:00Z',
      });

      expect(parsed.rpName, '');
      expect(parsed.userName, '');
      expect(parsed.userDisplayName, '');
      expect(parsed.signCount, 0);
      expect(parsed.backupEligible, isTrue);
      expect(parsed.backupState, isTrue);
      expect(parsed.algorithmLabel, 'EdDSA');
    });

    test('throws FormatException when required fields are missing', () {
      final valid = sample.toJson();
      for (final field in [
        'rpId',
        'credentialId',
        'userHandle',
        'privateKey',
        'algorithm',
        'createdAt',
      ]) {
        final bad = Map<String, dynamic>.from(valid)..remove(field);
        expect(
          () => VaultPasskey.fromJson(bad),
          throwsFormatException,
          reason: 'missing $field',
        );
      }
    });

    test('copyWith replaces only requested fields', () {
      final updated = sample.copyWith(signCount: 3, backupState: false);
      expect(updated.signCount, 3);
      expect(updated.backupState, isFalse);
      expect(updated.rpId, sample.rpId);
      expect(updated.privateKey, sample.privateKey);
      expect(updated, isNot(sample));
    });

    test('algorithmLabel maps standard COSE identifiers', () {
      for (final (alg, label) in [
        (-7, 'ES256'),
        (-8, 'EdDSA'),
        (-35, 'ES384'),
        (-36, 'ES512'),
        (-257, 'RS256'),
        (-999, 'COSE (-999)'),
      ]) {
        expect(sample.copyWith(algorithm: alg).algorithmLabel, label);
      }
    });

    test('matchesRpId follows WebAuthn relying-party scoping', () {
      expect(sample.matchesRpId('example.com'), isTrue);
      expect(sample.matchesRpId('EXAMPLE.COM.'), isTrue);
      expect(sample.matchesRpId('login.example.com'), isTrue);
      expect(sample.matchesRpId('a.b.example.com'), isTrue);
      expect(sample.matchesRpId('evil-example.com'), isFalse);
      expect(sample.matchesRpId('example.org'), isFalse);
      expect(sample.matchesRpId(''), isFalse);

      final subdomain = sample.copyWith(rpId: 'login.example.com');
      expect(subdomain.matchesRpId('login.example.com'), isTrue);
      expect(subdomain.matchesRpId('example.com'), isFalse);
    });
  });

  group('VaultAndroidApp and unknownFields (#3601)', () {
    const validDigestHex =
        '146de983c5730650d8eeb9952f34fc6416a08342e61dbea88a0496b23fcf44e5';
    const validDigestColon =
        '14:6D:E9:83:C5:73:06:50:D8:EE:B9:95:2F:34:FC:64:'
        '16:A0:83:42:E6:1D:BE:A8:8A:04:96:B2:3F:CF:44:E5';
    const otherDigestHex =
        'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff';

    const linkedJson = {
      'kind': 'entry',
      'name': 'Example Bank',
      'url': 'https://bank.example',
      'username': 'grace',
      'androidApps': [
        {
          'packageName': 'com.example.bank',
          'sha256CertFingerprints': [validDigestColon],
          'label': 'Example Bank',
        },
      ],
    };

    test('reads and writes an Android app link in Plaintext Layout 1', () {
      final data = VaultItemData.fromJson(linkedJson);

      final app = data.androidApps.single;
      expect(app.packageName, 'com.example.bank');
      expect(app.sha256CertFingerprints, [validDigestColon]);
      expect(app.label, 'Example Bank');
      expect(app.displayName, 'Example Bank');
      expect(data.unknownFields, isEmpty);
      expect(VaultItemData.decode(data.encode()).toJson(), linkedJson);
    });

    test(
      'omits label when empty and falls back displayName to packageName',
      () {
        final data = VaultItemData.fromJson({
          'kind': 'entry',
          'name': 'Mail',
          'androidApps': [
            {
              'packageName': 'com.example.mail',
              'sha256CertFingerprints': [validDigestColon],
            },
          ],
        });

        expect(data.androidApps.single.displayName, 'com.example.mail');
        expect(data.androidApps.single.toJson(), {
          'packageName': 'com.example.mail',
          'sha256CertFingerprints': [validDigestColon],
        });
      },
    );

    test('an entry with no Android apps writes no androidApps key', () {
      const data = VaultItemData(kind: VaultItemKind.entry, name: 'Mail');

      expect(data.toJson(), {'kind': 'entry', 'name': 'Mail'});
    });

    test('normalizes and formats SHA-256 fingerprints strictly', () {
      expect(
        VaultAndroidApp.normalizeSha256Fingerprint(validDigestColon),
        validDigestHex,
      );
      expect(
        VaultAndroidApp.normalizeSha256Fingerprint('  $validDigestHex  '),
        validDigestHex,
      );
      expect(
        VaultAndroidApp.formatSha256Fingerprint(validDigestHex),
        validDigestColon,
      );
      expect(VaultAndroidApp.normalizeSha256Fingerprint(''), isNull);
      expect(VaultAndroidApp.normalizeSha256Fingerprint('AB:CD'), isNull);
      expect(VaultAndroidApp.normalizeSha256Fingerprint('z' * 64), isNull);
    });

    test('matches only when both packageName and SHA-256 digest match', () {
      const app = VaultAndroidApp(
        packageName: 'com.example.bank',
        sha256CertFingerprints: [validDigestColon],
        label: 'Example Bank',
      );

      expect(app.matches('com.example.bank', validDigestHex), isTrue);
      expect(app.matches('com.example.bank', validDigestColon), isTrue);

      // Never match on package name alone.
      expect(app.matches('com.example.bank', otherDigestHex), isFalse);
      expect(app.matches('com.example.bank', ''), isFalse);
      expect(app.matches('com.example.bank', 'AB:CD'), isFalse);

      // Never match a different package even with the same certificate.
      expect(app.matches('com.evil.bank', validDigestHex), isFalse);

      // An entry with no valid fingerprints never matches anything.
      const emptyFp = VaultAndroidApp(
        packageName: 'com.example.bank',
        sha256CertFingerprints: [],
      );
      expect(emptyFp.matches('com.example.bank', validDigestHex), isFalse);

      const bogusFp = VaultAndroidApp(
        packageName: 'com.example.bank',
        sha256CertFingerprints: ['AB:CD'],
      );
      expect(bogusFp.matches('com.example.bank', 'AB:CD'), isFalse);
    });

    test('mergeWith deduplicates fingerprints and preserves/updates label', () {
      const initial = VaultAndroidApp(
        packageName: 'com.example.bank',
        sha256CertFingerprints: [validDigestColon],
      );
      final merged = initial.mergeWith(
        const VaultAndroidApp(
          packageName: 'com.example.bank',
          sha256CertFingerprints: [validDigestHex, otherDigestHex],
          label: 'Example Bank',
        ),
      );

      expect(merged.sha256CertFingerprints, [validDigestColon, otherDigestHex]);
      expect(merged.label, 'Example Bank');
    });

    test(
      'skips malformed androidApps elements without failing item decode',
      () {
        final data = VaultItemData.fromJson({
          'kind': 'entry',
          'name': 'Bank',
          'androidApps': [
            'not-a-map',
            {'packageName': ''},
            {
              'packageName': 'com.example.bank',
              'sha256CertFingerprints': [validDigestColon],
            },
          ],
        });

        expect(data.androidApps, hasLength(1));
        expect(data.androidApps.single.packageName, 'com.example.bank');
      },
    );

    test('unrecognized fields from newer apps survive a round trip', () {
      final json = {
        ...linkedJson,
        'favorite': true,
        'futureNested': {'version': 2},
      };

      final data = VaultItemData.decode(VaultItemData.fromJson(json).encode());

      expect(data.unknownFields.keys, ['favorite', 'futureNested']);
      expect(data.toJson(), json);
    });

    test(
      'copyWith updates supplied fields and keeps androidApps and unknownFields',
      () {
        final data = VaultItemData.fromJson({
          ...linkedJson,
          'folderId': 7,
          'customFields': [
            {'label': 'PIN', 'value': '1234', 'hidden': true},
          ],
          'favorite': true,
        });

        final edited = data.copyWith(username: 'ada');
        expect(edited.toJson(), {...data.toJson(), 'username': 'ada'});

        final noFolder = data.copyWith(clearFolder: true);
        expect(noFolder.folderId, isNull);
        expect(noFolder.androidApps.single.packageName, 'com.example.bank');
        expect(noFolder.unknownFields, {'favorite': true});
      },
    );

    test('clearing a known field never resurrects it from unknownFields', () {
      final data = VaultItemData.fromJson({
        'kind': 'entry',
        'name': 'Old',
        'password': 'secret',
      }).copyWith(password: '');

      expect(data.toJson().containsKey('password'), isFalse);
    });
  });
}
