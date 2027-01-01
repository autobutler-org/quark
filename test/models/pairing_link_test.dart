// cspell:ignore COPD SQHG JNKJ EFGH IJKL MNOP
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/pairing_link.dart';
import 'package:quark/models/quark_connect_info.dart';

const _id = 'COPD-SQHG-JNKJ-C4RA';

/// #6091: the Connect a device QR code is a `quark://app/connect` link, so a
/// phone's camera opens it in the app, and the app reads it back as the same
/// pairing link the written-out web address is.
void main() {
  group('PairingLink.toAppUri', () {
    test('writes the home host and the ID in the app scheme', () {
      expect(
        const PairingLink(
          address: 'https://quark.local',
          quarkId: _id,
        ).toAppUri().toString(),
        'quark://app/connect?h=quark.local&id=$_id',
      );
    });

    test('keeps a plain-HTTP scheme and a port that is not the default', () {
      expect(
        const PairingLink(
          address: 'http://192.168.1.20:8080',
          quarkId: _id,
        ).toAppUri().toString(),
        'quark://app/connect?h=192.168.1.20&s=http&p=8080&id=$_id',
      );
      expect(
        const PairingLink(
          address: 'https://quark.local:443',
          quarkId: _id,
        ).toAppUri().toString(),
        'quark://app/connect?h=quark.local&id=$_id',
      );
    });

    test('makes none for an address off the home network', () {
      for (final address in [
        'https://quark.example.com',
        'https://8.8.8.8',
        '/',
        'ftp://quark.local',
      ]) {
        expect(
          PairingLink(address: address, quarkId: _id).toAppUri(),
          isNull,
          reason: address,
        );
      }
    });

    test('reads back as the same pairing link', () {
      for (final address in [
        'https://quark.local',
        'http://192.168.1.20:8080',
        'https://den.local:8443',
      ]) {
        final link = PairingLink(address: address, quarkId: _id);
        expect(
          PairingLink.tryParseRoute(link.toAppUri()!, isWeb: false),
          link,
          reason: address,
        );
      }
    });

    test('carries only the address and the ID', () {
      final uri = const PairingLink(
        address: 'https://quark.local',
        quarkId: _id,
      ).toAppUri()!;
      expect(uri.queryParameters.keys.toSet(), {'h', 'id'});
    });
  });

  group('PairingLink.tryParseRoute with an app link', () {
    test('reads the host and a lowercase ID', () {
      expect(
        PairingLink.tryParseRoute(
          Uri.parse('quark://app/connect?h=Quark.Local&id=copd-sqhg-jnkj-c4ra'),
          isWeb: false,
        ),
        const PairingLink(address: 'https://quark.local', quarkId: _id),
      );
    });

    test('reads the same query when the platform routes only the path', () {
      expect(
        PairingLink.tryParseRoute(
          Uri.parse('/connect?h=quark.local&id=$_id'),
          isWeb: false,
        ),
        const PairingLink(address: 'https://quark.local', quarkId: _id),
      );
    });

    test('a browser ignores h and stays on its own origin', () {
      expect(
        PairingLink.tryParseRoute(
          Uri.parse('/connect?h=quark.local&id=$_id'),
          isWeb: true,
        ),
        const PairingLink(address: '/', quarkId: _id),
      );
    });

    test('refuses a link that points off the home network or is broken', () {
      for (final query in [
        'h=evil.example.com&id=$_id',
        'h=8.8.8.8&id=$_id',
        'h=quark.local/evil&id=$_id',
        'h=user@quark.local&id=$_id',
        'id=$_id',
        'h=quark.local&s=ftp&id=$_id',
        'h=quark.local&p=0&id=$_id',
        'h=quark.local&p=http&id=$_id',
        'h=quark.local&id=bad',
        'h=quark.local',
      ]) {
        expect(
          PairingLink.tryParseRoute(
            Uri.parse('quark://app/connect?$query'),
            isWeb: false,
          ),
          isNull,
          reason: query,
        );
      }
    });

    test('refuses another app path', () {
      expect(
        PairingLink.tryParseRoute(
          Uri.parse('quark://app/add-quark?h=quark.local&id=$_id'),
          isWeb: false,
        ),
        isNull,
      );
    });
  });

  group('QuarkConnectInfo.appLink', () {
    test('is the home address and ID in the app scheme', () {
      const info = QuarkConnectInfo(
        homeAddress: 'https://quark.local',
        fingerprint: 'abcd-efgh-ijkl-mnop',
        pairingLink: 'https://quark.local/connect?id=ABCD-EFGH-IJKL-MNOP',
      );
      expect(
        info.appLink,
        'quark://app/connect?h=quark.local&id=ABCD-EFGH-IJKL-MNOP',
      );
    });

    test('falls back to the web link when it cannot make one', () {
      for (final info in [
        const QuarkConnectInfo(
          homeAddress: 'https://quark.local',
          fingerprint: '',
          pairingLink: 'https://quark.local/connect?id=',
        ),
        const QuarkConnectInfo(
          homeAddress: 'https://quark.example.com',
          fingerprint: 'ABCD-EFGH-IJKL-MNOP',
          pairingLink:
              'https://quark.example.com/connect?id=ABCD-EFGH-IJKL-MNOP',
        ),
      ]) {
        expect(info.appLink, info.pairingLink);
      }
    });
  });
}
