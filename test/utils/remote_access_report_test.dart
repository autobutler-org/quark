import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/device_pairing_store.dart';
import 'package:quark/services/remote_access_service.dart';
import 'package:quark/utils/remote_access_diagnostics.dart';
import 'package:quark/utils/remote_access_report.dart';
import 'package:quark_widgets/quark_widgets.dart';

// cspell:ignore tskey nodekey mkey kAbCdEf GhIjKlMn OpQrStUv WxYz CNTRL
// Fixtures that look like the real thing. None may reach a report.
const _authKey = 'tskey-auth-kAbCdEf1CNTRL-GhIjKlMnOpQrStUvWxYz0123456789';
const _preAuthKey = 'tskey-client-k9Zy8Xw7CNTRL-0123456789abcdefABCDEF';
const _nodeKey =
    'nodekey:3f2a9b7c1d0e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a';
const _householdToken = 'hht_5f4dcc3b5aa765d61d8327deb882cf99a1b2c3d4';
const _sessionToken =
    'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJtYXJnYXJldCJ9.c2lnbmF0dXJl';
const _household = 'household-0123456789abcdef';
const _nodeName = 'quark-abcd1234';
const _username = 'margaret.h';
const _email = 'margaret@example.com';
const _deviceId = 'pair-8f14e45fceea167a5a36dedd4bea2543';
const _homeAddress = 'https://192.168.1.20';
const _homeIp = '192.168.1.20';
const _remoteAddress = 'http://100.64.0.7:80';
const _remoteIp = '100.64.0.7';
const _publicIp = '203.0.113.45';
const _ipv6 = 'fd7a:115c:a1e0::1234';
const _controlUrl = 'https://control.example.org/register?key=abc';

const _secrets = [
  _authKey,
  _preAuthKey,
  _nodeKey,
  _householdToken,
  _sessionToken,
  _household,
  _nodeName,
  _username,
  _email,
  _deviceId,
  _homeAddress,
  _homeIp,
  _remoteAddress,
  _remoteIp,
  _publicIp,
  _ipv6,
  _controlUrl,
  // Pieces of the above that would still identify something on their own.
  'kAbCdEf1CNTRL',
  '0123456789abcdef',
  'abcd1234',
  'margaret',
  '5f4dcc3b5aa765d61d8327deb882cf99',
];

/// #3613: the copyable report never carries a key, token, account name,
/// device ID or address, even when the setup log and error text hold them.
void main() {
  group('redactDiagnosticText', () {
    test('removes every kind of secret from error text', () {
      final raw = [
        'start tailscaled: dial $_remoteAddress: connection refused',
        'enroll with $_authKey and $_preAuthKey failed',
        'node $_nodeKey at $_ipv6 rejected',
        'Authorization: Bearer $_sessionToken',
        'household_token=$_householdToken household $_household',
        'peer $_nodeName at $_publicIp:41641 via $_controlUrl',
        'device $_deviceId for $_email ($_homeIp)',
      ].join('\n');
      final clean = redactDiagnosticText(raw, known: [_username]);
      for (final secret in _secrets) {
        expect(clean, isNot(contains(secret)), reason: secret);
      }
      expect(clean, contains('connection refused'));
      expect(clean, contains(redactedMarker));
    });

    test('removes known values wherever they appear', () {
      expect(
        redactDiagnosticText(
          'signed in as Margaret.H today',
          known: [_username],
        ),
        'signed in as $redactedMarker today',
      );
    });

    test('leaves plain words and times alone', () {
      const words =
          'Last connected: 2026-12-14 09:41. Status: Connected. '
          '2026-12-14T09:41:00.000Z asking the Quark for a key';
      expect(redactDiagnosticText(words), words);
    });

    test('removes a full eight-group IPv6 address', () {
      expect(
        redactDiagnosticText('peer 2001:db8:85a3:0:0:8a2e:370:7334 answered'),
        'peer $redactedMarker answered',
      );
    });
  });

  group('describeAddress', () {
    test('names where an address points without the address', () {
      expect(describeAddress(_homeAddress), 'private network');
      expect(describeAddress(_remoteAddress), 'private network');
      expect(describeAddress('http://[fd7a:115c::1]:80'), 'private network');
      expect(describeAddress('https://$_publicIp'), 'internet address');
      expect(describeAddress('https://quark.local'), 'local name');
      expect(describeAddress('https://quark.example.com'), 'internet name');
      expect(describeAddress(null), 'not set');
    });
  });

  test(
    'a phone report built from real-looking fixtures holds none of them',
    () {
      final at = DateTime.utc(2026, 12, 14, 9, 41);
      final lines = phoneDiagnostics(
        paired: false,
        pause: DevicePauseChoice.hour,
        pauseUntil: at.add(const Duration(hours: 1)),
        rePairOnHold: true,
        lastPairing: PairingOutcome.quarkRefused,
        lastPairingAt: at,
        nodeState: PhoneNodeState.needsSignIn,
        nodeConnectedAt: at,
        nodeFailedAt: at,
        mode: ConnectionMode.offline,
        quark: const RemoteAccessStatus(
          enabled: true,
          connected: true,
          remoteUrl: _remoteAddress,
          error: 'provision: $_householdToken rejected',
          household: _household,
          nodeName: _nodeName,
        ),
        quarkAt: at,
        test: PhoneConnectionTest(home: false, remote: false, at: at),
      );
      final report = phoneRemoteAccessReport(
        lines: lines,
        setupLog: [
          '$at the Quark re-enrolled at $_remoteAddress since this phone '
              'paired with http://$_publicIp:80; dropping the pairing',
          '$at asking the Quark for a key',
          '$at the node did not start: enroll $_authKey for $_deviceId: '
              'NeedsLogin at $_controlUrl (node $_nodeKey, $_ipv6)',
          '$at the Quark did not pair this phone: ApiException(409, '
              '$_email $_sessionToken $_household)',
        ],
        host: HostEntry(
          name: 'Home',
          hostAddress: _homeAddress,
          remoteAddress: _remoteAddress,
          household: _household,
          nodeName: _nodeName,
        ),
        username: _username,
        appVersion: '1.4.0 (52)',
        quarkVersion: '1.4.0 (abc1234)',
        platform: 'Android',
        now: at,
      );
      for (final secret in _secrets) {
        expect(report, isNot(contains(secret)), reason: secret);
      }
      // And it still says what support needs.
      expect(report, contains('Quark remote access report: this phone'));
      expect(report, contains('App version: 1.4.0 (52)'));
      expect(report, contains('Quark version: 1.4.0 (abc1234)'));
      expect(report, contains('Platform: Android'));
      expect(report, contains('Home address: private network'));
      expect(report, contains('Remote address: assigned'));
      expect(report, contains('Waiting to set up again: Yes'));
      expect(report, contains('Remote check: No answer through remote access'));
      expect(report, contains('Recent setup steps:'));
    },
  );

  test(
    'a Quark report holds no secrets and says enabled and connected apart',
    () {
      final at = DateTime.utc(2026, 12, 14, 9, 41);
      final report = buildRemoteAccessReport(
        subject: 'your Quark',
        diagnostics: quarkDiagnostics(
          RemoteAccessDiagnostics(
            requested: true,
            enabled: true,
            needsSetup: false,
            setUp: true,
            canPairDevices: true,
            connected: false,
            state: QuarkNodeState.failed,
            problem: 'keyRejected',
            addressAssigned: false,
            lastContact: at,
            lastFailure: at,
            testAnswering: false,
            testedAt: at,
            checkedAt: at,
          ),
        ),
        appVersion: '1.4.0',
        quarkVersion: '1.4.0',
        platform: 'iOS',
        now: at,
        known: [_username, _household],
      );
      for (final secret in _secrets) {
        expect(report, isNot(contains(secret)), reason: secret);
      }
      expect(report, contains('Turned on by an admin: Yes'));
      expect(report, contains('Actually connected: No'));
      expect(report, contains('Status: Not working'));
      expect(report, contains('Remote address: Not assigned'));
    },
  );

  test('a Linux desktop report says "this computer" and strips secrets', () {
    final at = DateTime.utc(2026, 12, 14, 9, 41);
    final lines = phoneDiagnostics(
      paired: true,
      pause: null,
      pauseUntil: null,
      rePairOnHold: false,
      lastPairing: PairingOutcome.quarkRefused,
      lastPairingAt: at,
      nodeState: PhoneNodeState.connected,
      nodeConnectedAt: at,
      nodeFailedAt: null,
      mode: ConnectionMode.remote,
      quark: null,
      quarkAt: null,
      test: null,
      platform: TargetPlatform.linux,
    );
    final report = phoneRemoteAccessReport(
      lines: lines,
      setupLog: ['$at enroll $_authKey for $_deviceId failed at $_controlUrl'],
      host: HostEntry(
        name: 'Home',
        hostAddress: _homeAddress,
        remoteAddress: _remoteAddress,
        household: _household,
        nodeName: _nodeName,
      ),
      username: _username,
      appVersion: '1.4.0',
      quarkVersion: '1.4.0',
      platform: 'Linux',
      targetPlatform: TargetPlatform.linux,
      now: at,
    );
    for (final secret in _secrets) {
      expect(report, isNot(contains(secret)), reason: secret);
    }
    expect(report, contains('Quark remote access report: this computer'));
    expect(report, contains('Platform: Linux'));
    expect(report, contains('Set up on this computer: Yes'));
    expect(report, contains('Remote access on this computer: Connected'));
    expect(report, contains("Your Quark can't add this computer"));
    expect(report, isNot(contains('this phone')));
  });
}
