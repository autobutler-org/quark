import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/connect_phone_controller.dart';
import 'package:quark/models/connect_link.dart';
import 'package:quark/services/sessions_service.dart';

const _fp = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

ConnectCode _code({
  List<String> hosts = const ['quark.local', '192.168.1.20'],
}) => (
  code: 'c0de',
  expiresIn: const Duration(minutes: 2),
  hosts: hosts,
  certificateSha256: _fp,
);

void main() {
  group('linkFor', () {
    test('carries the Quark’s hosts, fingerprint and code', () {
      final link = ConnectPhoneController.linkFor(
        _code(),
        Uri.parse('https://quark.local/settings/connect-phone'),
      );
      expect(link.hosts, ['quark.local', '192.168.1.20']);
      expect(link.scheme, 'https');
      expect(link.port, isNull);
      expect(link.certificateSha256, _fp);
      expect(link.code, 'c0de');
    });

    test('adds the browser’s own host last, unless it is this machine', () {
      expect(
        ConnectPhoneController.linkFor(
          _code(),
          Uri.parse('https://den.lan:8443/'),
        ).addresses,
        [
          'https://quark.local:8443',
          'https://192.168.1.20:8443',
          'https://den.lan:8443',
        ],
      );
      for (final origin in ['http://localhost:8080/', 'http://127.0.0.1/']) {
        final link = ConnectPhoneController.linkFor(_code(), Uri.parse(origin));
        expect(link.hosts, ['quark.local', '192.168.1.20'], reason: origin);
        expect(link.scheme, 'http');
      }
    });

    test('drops the last hosts until the link fits in a QR code', () {
      final link = ConnectPhoneController.linkFor(
        _code(
          hosts: [
            'quark.local',
            for (var i = 0; i < 12; i++) '192.168.100.${100 + i}',
          ],
        ),
        Uri.parse('https://quark.local/'),
      );
      expect(link.fitsQrCode, isTrue);
      expect(link.hosts.first, 'quark.local');
      expect(link.hosts.length, lessThan(13));
    });

    test('reads back on the phone', () {
      final link = ConnectPhoneController.linkFor(
        _code(),
        Uri.parse('https://quark.local/'),
      );
      final read = ConnectLink.parse(link.toUri())!;
      expect(read.addresses, ['https://quark.local', 'https://192.168.1.20']);
      expect(read.code, 'c0de');
    });
  });

  testWidgets('makes a code and counts it down until it runs out', (
    tester,
  ) async {
    var now = DateTime(2026, 12, 15, 9);
    final controller = ConnectPhoneController(
      create: () async => _code(),
      origin: Uri.parse('https://quark.local/'),
      now: () => now,
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.isLoading, isFalse);
    expect(controller.error, isNull);
    expect(controller.link, startsWith('quark://app/add-quark?v=1'));
    expect(controller.remaining, const Duration(minutes: 2));

    now = now.add(const Duration(seconds: 25));
    await tester.pump(const Duration(seconds: 1));
    expect(controller.remaining, const Duration(seconds: 95));

    now = now.add(const Duration(minutes: 5));
    await tester.pump(const Duration(seconds: 1));
    expect(controller.remaining, Duration.zero);
  });

  test('keeps a failure for the page to word', () async {
    final failure = Exception('boom');
    final controller = ConnectPhoneController(
      create: () async => throw failure,
      origin: Uri.parse('https://quark.local/'),
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.error, same(failure));
    expect(controller.link, isNull);
    expect(controller.isLoading, isFalse);
  });

  test('a new code replaces the old one', () async {
    var made = 0;
    final controller = ConnectPhoneController(
      create: () async {
        made++;
        return _code();
      },
      origin: Uri.parse('https://quark.local/'),
    );
    addTearDown(controller.dispose);

    await controller.load();
    await controller.load();
    expect(made, 2);
    expect(controller.link, isNotNull);
  });
}
