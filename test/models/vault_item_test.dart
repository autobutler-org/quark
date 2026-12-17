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
}
