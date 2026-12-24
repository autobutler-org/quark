import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/invite_link.dart';

void main() {
  const sampleCode = 'abcdefghijklmnopqrstuvwxyz234567';
  const sampleFp =
      '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

  group('InviteLink', () {
    test('round-trips a quark://app/invite deep link with hosts and cert', () {
      const link = InviteLink(
        code: sampleCode,
        hosts: ['kitchen.local', '192.168.1.20'],
        name: 'kitchen',
        certificateSha256: sampleFp,
      );

      final uri = link.toAppUri();
      expect(uri.scheme, 'quark');
      expect(uri.host, 'app');
      expect(uri.path, '/invite');
      expect(link.fitsQrCode, isTrue);

      final parsed = InviteLink.parseRouteUri(uri);
      expect(parsed, isNotNull);
      expect(parsed!.code, sampleCode);
      expect(parsed.hosts, const ['kitchen.local', '192.168.1.20']);
      expect(parsed.name, 'kitchen');
      expect(parsed.certificateSha256, sampleFp);
      expect(parsed.addresses, const [
        'https://kitchen.local',
        'https://192.168.1.20',
      ]);
    });

    test('parseInput accepts deep link, web link, and bare code', () {
      final fromCode = InviteLink.parseInput('  $sampleCode  ');
      expect(fromCode?.code, sampleCode);
      expect(fromCode?.hasHosts, isFalse);

      final fromWeb = InviteLink.parseInput(
        'https://kitchen.local/invite?c=$sampleCode',
      );
      expect(fromWeb?.code, sampleCode);
      expect(fromWeb?.hosts, const ['kitchen.local']);

      final fromApp = InviteLink.parseInput(
        'quark://app/invite?v=1&n=kitchen&h=kitchen.local&c=$sampleCode',
      );
      expect(fromApp?.code, sampleCode);
      expect(fromApp?.hosts, const ['kitchen.local']);
      expect(fromApp?.displayName, 'kitchen');
    });

    test('rejects unknown version, non-local hosts, and invalid codes', () {
      expect(
        InviteLink.parseRouteUri(
          Uri.parse('quark://app/invite?v=2&h=kitchen.local&c=$sampleCode'),
        ),
        isNull,
      );
      expect(
        InviteLink.parseRouteUri(
          Uri.parse('quark://app/invite?v=1&h=evil.example.com&c=$sampleCode'),
        ),
        isNull,
      );
      expect(InviteLink.parseInput('too-short'), isNull);
      expect(InviteLink.parseInput('https://example.com/other'), isNull);
    });

    test('forCreated drops trailing hosts when needed to fit QR budget', () {
      final link = InviteLink.forCreated(
        code: sampleCode,
        hosts: [
          'kitchen.local',
          '192.168.1.20',
          '192.168.1.21',
          '192.168.1.22',
          '192.168.1.23',
          '192.168.1.24',
          '192.168.1.25',
          '192.168.1.26',
          '192.168.1.27',
        ],
        quarkName: 'kitchen',
        certificateSha256: sampleFp,
      );
      expect(link.hosts.first, 'kitchen.local');
      expect(link.fitsQrCode, isTrue);
    });
  });
}
