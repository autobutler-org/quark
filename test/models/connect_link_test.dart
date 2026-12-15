import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/connect_link.dart';

const _fp = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

void main() {
  test('writes a quark://app/add-quark link that reads back the same', () {
    const link = ConnectLink(
      hosts: ['quark.local', '192.168.1.20'],
      name: 'quark',
      port: 8443,
      certificateSha256: _fp,
      code: 'c0de',
    );
    final uri = link.toUri();
    expect(uri.scheme, 'quark');
    expect(uri.host, 'app');
    expect(uri.path, '/add-quark');
    expect(uri.queryParametersAll['h'], ['quark.local', '192.168.1.20']);
    expect(uri.queryParameters.containsKey('s'), isFalse);

    final read = ConnectLink.parse(Uri.parse(uri.toString()))!;
    expect(read.hosts, link.hosts);
    expect(read.name, 'quark');
    expect(read.scheme, 'https');
    expect(read.port, 8443);
    expect(read.certificateSha256, _fp);
    expect(read.code, 'c0de');
    expect(read.addresses, [
      'https://quark.local:8443',
      'https://192.168.1.20:8443',
    ]);
  });

  test('a plain HTTP Quark keeps its scheme and default port', () {
    const link = ConnectLink(hosts: ['192.168.1.20'], scheme: 'http');
    final read = ConnectLink.parse(link.toUri())!;
    expect(read.scheme, 'http');
    expect(read.addresses, ['http://192.168.1.20']);
    expect(read.certificateSha256, isNull);
    expect(read.code, isNull);
  });

  test('a sticker with only a host is the same format', () {
    final read = ConnectLink.parse(
      Uri.parse('quark://app/add-quark?v=1&h=quark.local'),
    )!;
    expect(read.addresses, ['https://quark.local']);
    expect(read.displayName, 'quark');
  });

  test('names the Quark after its first name, not an address', () {
    expect(
      const ConnectLink(hosts: ['192.168.1.20', 'den.local']).displayName,
      'den',
    );
    expect(const ConnectLink(hosts: ['10.0.0.2']).displayName, '10.0.0.2');
    expect(
      const ConnectLink(hosts: ['den.local'], name: 'Den').displayName,
      'Den',
    );
  });

  test('drops hosts that are not on the home network', () {
    final read = ConnectLink.parse(
      Uri.parse(
        'quark://app/add-quark?v=1&h=evil.example.com&h=8.8.8.8&h=quark.local',
      ),
    )!;
    expect(read.hosts, ['quark.local']);
    expect(
      ConnectLink.parse(
        Uri.parse('quark://app/add-quark?v=1&h=evil.example.com'),
      ),
      isNull,
    );
  });

  test('refuses what it cannot use', () {
    for (final query in [
      'h=quark.local',
      'v=2&h=quark.local',
      'v=1',
      'v=1&h=',
      'v=1&h=user@quark.local',
      'v=1&h=quark.local/path',
      'v=1&h=quark.local:99',
      'v=1&h=quark.local&s=ftp',
      'v=1&h=quark.local&p=0',
      'v=1&h=quark.local&p=99999',
      'v=1&h=quark.local&p=x',
      'v=1&h=quark.local&fp=abc',
    ]) {
      expect(
        ConnectLink.parse(Uri.parse('quark://app/add-quark?$query')),
        isNull,
        reason: query,
      );
    }
  });

  test('carries the fingerprint as base64url, small enough to scan', () {
    final uri = const ConnectLink(
      hosts: ['quark.local'],
      certificateSha256: _fp,
    ).toUri();
    expect(uri.queryParameters['fp'], hasLength(43));
    expect(ConnectLink.parse(uri)!.certificateSha256, _fp);
    expect(
      ConnectLink.parse(
        Uri.parse('quark://app/add-quark?v=1&h=quark.local&fp=$_fp'),
      ),
      isNull,
      reason: 'hex is not the link format',
    );
  });

  test('a typical link with a code fits in a QR code', () {
    final link = ConnectLink(
      hosts: const ['quark.local', '192.168.100.200'],
      port: 8443,
      certificateSha256: _fp,
      code: 'f' * 64,
    );
    expect(link.fitsQrCode, isTrue);
  });
}
