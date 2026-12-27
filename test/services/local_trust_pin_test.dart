import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/local_media_proxy.dart';
import 'package:quark/services/local_trust.dart';
import 'package:quark/services/local_trust_pin_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';

/// A certificate that is nothing but its DER bytes, which is all pinning
/// reads.
class _FakeCertificate implements X509Certificate {
  _FakeCertificate(String content)
    : der = Uint8List.fromList(utf8.encode(content));

  @override
  final Uint8List der;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// #2721: the certificate callbacks pin a saved Quark's certificate by the
/// SHA-256 of its DER encoding.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const home = 'https://home.local';

  setUpAll(mockSecureStorage);

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'Home', 'hostAddress': home},
      ]),
    });
    await AppSettings.instance.load();
  });

  group('checkCertificatePin', () {
    test('nothing pinned is a first use', () {
      expect(
        checkCertificatePin(pinned: null, presented: 'aa'),
        CertificatePinCheck.firstUse,
      );
    });

    test('the pinned certificate matches', () {
      expect(
        checkCertificatePin(pinned: 'aa', presented: 'aa'),
        CertificatePinCheck.match,
      );
    });

    test('any other certificate is a mismatch', () {
      expect(
        checkCertificatePin(pinned: 'aa', presented: 'ab'),
        CertificatePinCheck.mismatch,
      );
    });
  });

  test('the fingerprint is the SHA-256 of the DER bytes in hex', () {
    expect(
      certificateSha256(_FakeCertificate('abc')),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
  });

  test('a client built for a Quark pins it, then refuses another', () {
    final genuine = _FakeCertificate('genuine');
    final forged = _FakeCertificate('forged');

    expect(acceptsPinnedCertificate(genuine, home), isTrue);
    expect(
      acceptsPinnedCertificate(genuine, '$home$apiBasePath/health'),
      isTrue,
    );
    expect(acceptsPinnedCertificate(forged, home), isFalse);
    expect(AppSettings.instance.certificateChangedFor(home), isTrue);
  });

  test('a client built for no Quark checks the host it is told', () async {
    final genuine = _FakeCertificate('genuine');
    final forged = _FakeCertificate('forged');

    expect(
      acceptsReportedPinnedCertificate(genuine, 'home.local', 443),
      isTrue,
    );
    expect(
      acceptsReportedPinnedCertificate(forged, 'home.local', 443),
      isFalse,
    );
    // iOS reports the resolved address: only a pinned certificate passes.
    expect(acceptsReportedPinnedCertificate(genuine, '10.0.0.7', 443), isTrue);
    expect(acceptsReportedPinnedCertificate(forged, '10.0.0.7', 443), isFalse);

    // Forgetting the pin does not let the next certificate in unseen (#3182).
    await AppSettings.instance.forgetCertificate(home);
    expect(
      acceptsReportedPinnedCertificate(forged, 'home.local', 443),
      isFalse,
    );
    expect(
      AppSettings.instance.pendingCertificateFor(home),
      certificateSha256(forged),
    );
  });

  group('a Quark on the household\'s own network (#5660)', () {
    const direct = 'https://100.64.0.7:443';
    final genuine = _FakeCertificate('genuine');
    final forged = _FakeCertificate('forged');
    final settings = AppSettings.instance;

    setUp(() async {
      await settings.setOwnTailnet(home, true);
      await settings.setRemoteAddress(home, direct);
    });

    test('is never trusted on first use', () {
      expect(settings.isOwnTailnetAddress(direct), isTrue);
      expect(acceptsPinnedCertificate(genuine, direct), isFalse);
      expect(
        acceptsReportedPinnedCertificate(genuine, '100.64.0.7', 443),
        isFalse,
      );
      expect(settings.pinnedCertificateFor(direct), isNull);
    });

    test('must present the certificate pinned at home', () async {
      expect(acceptsPinnedCertificate(genuine, home), isTrue);
      expect(
        acceptsPinnedCertificate(genuine, 'wss://100.64.0.7/api/v1/events'),
        isTrue,
      );
      expect(acceptsPinnedCertificate(forged, direct), isFalse);
      expect(
        acceptsReportedPinnedCertificate(forged, '100.64.0.7', 443),
        isFalse,
      );
      expect(
        settings.pinnedCertificateFor('$direct/upload'),
        certificateSha256(genuine),
      );
      // Forgetting it at home does not leave the address unchecked.
      await settings.forgetCertificate(home);
      expect(acceptsPinnedCertificate(genuine, direct), isTrue);
      expect(acceptsPinnedCertificate(forged, direct), isFalse);
    });

    test('is no such address once it leaves that network', () async {
      expect(mediaNeedsLocalProxy(Uri.parse(direct)), isTrue);
      await settings.setOwnTailnet(home, false);
      expect(settings.isOwnTailnetAddress(direct), isFalse);
      expect(mediaNeedsLocalProxy(Uri.parse(direct)), isFalse);
      expect(settings.isOwnTailnetAddress('https://100.64.0.8'), isFalse);
    });

    test('survives a restart and a rename', () async {
      final entry = settings.hosts.single;
      expect(HostEntry.fromJson(entry.toJson()).ownTailnet, isTrue);
      expect(
        HostEntry(name: 'Home', hostAddress: home).toJson(),
        isNot(contains('ownTailnet')),
      );
    });
  });
}
