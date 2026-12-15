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
}
