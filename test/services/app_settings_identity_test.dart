import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/services/app_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';

/// #4873: server identity pinning on HostEntry and explicit re-pairing state
/// (forgetIdentity / confirmIdentity / changeHostAddress), modeled on #3182.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const home = 'https://home.local';
  const cabin = 'https://cabin.local';
  final keyA = base64Encode(Uint8List.fromList(List.filled(32, 1)));
  final keyB = base64Encode(Uint8List.fromList(List.filled(32, 2)));
  final idA = quarkIdFromPublicKeyBase64(keyA)!;
  final idB = quarkIdFromPublicKeyBase64(keyB)!;
  final settings = AppSettings.instance;

  setUpAll(mockSecureStorage);

  Future<void> load([Map<String, Object> extra = const {}]) async {
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'Home', 'hostAddress': home},
        {'name': 'Cabin', 'hostAddress': cabin},
      ]),
      'activeHostIndex': 0,
      ...extra,
    });
    await settings.load();
  }

  group('HostEntry.identityPublicKey', () {
    test('roundtrip preserves identityPublicKey and computes quarkId', () {
      final entry = HostEntry(
        name: 'Home',
        hostAddress: home,
        identityPublicKey: keyA,
      );
      final json = entry.toJson();
      final restored = HostEntry.fromJson(json);

      expect(json['identityPublicKey'], keyA);
      expect(restored.identityPublicKey, keyA);
      expect(restored.quarkId, idA);
    });

    test(
      'omits identityPublicKey when null and ignores invalid stored values',
      () {
        final json = HostEntry(name: 'Home', hostAddress: home).toJson();
        expect(json.containsKey('identityPublicKey'), isFalse);

        final bad = HostEntry.fromJson({
          'name': 'Home',
          'hostAddress': home,
          'identityPublicKey': 'not-a-valid-32-byte-key',
        });
        expect(bad.identityPublicKey, isNull);
        expect(bad.quarkId, isNull);
      },
    );
  });

  group('AppSettings identity pinning and re-pairing (#4873)', () {
    test(
      'pinIdentity pins an unpinned saved host and never overwrites',
      () async {
        await load();
        expect(settings.hasIdentityFor(home), isFalse);

        await settings.pinIdentity(home, keyA);
        expect(settings.pinnedIdentityFor(home), keyA);
        expect(settings.pinnedQuarkIdFor(home), idA);
        expect(settings.hosts.first.identityPublicKey, keyA);

        // Does not replace an existing pin.
        await settings.pinIdentity(home, keyB);
        expect(settings.pinnedIdentityFor(home), keyA);

        // Does not pin an unsaved address.
        await settings.pinIdentity('https://other.local', keyA);
        expect(settings.hasIdentityFor('https://other.local'), isFalse);
      },
    );

    test(
      'setRemoteAddress, setSupportInfo and moveHost preserve the pin',
      () async {
        await load();
        await settings.pinIdentity(home, keyA);

        await settings.setRemoteAddress(home, 'http://100.64.0.7:80');
        expect(settings.pinnedIdentityFor(home), keyA);

        await settings.setSupportInfo(
          home,
          household: 'hh-1',
          nodeName: 'quark-1',
        );
        expect(settings.pinnedIdentityFor(home), keyA);

        await settings.moveHost(home, 'https://den.local');
        expect(settings.pinnedIdentityFor('https://den.local'), keyA);
        expect(settings.hosts.first.household, 'hh-1');
      },
    );

    test(
      'forgetIdentity persists across restart and blocks blind TOFU',
      () async {
        await load();
        await settings.pinIdentity(home, keyA);
        settings.recordIdentityMismatch(home, presentedId: idB);

        await settings.forgetIdentity(home);

        expect(settings.hasIdentityFor(home), isFalse);
        expect(settings.identityChangedFor(home), isFalse);
        expect(settings.forgottenIdentityFor(home), keyA);
        expect(settings.forgottenQuarkIdFor(home), idA);

        // Simulate restart with stored prefs.
        final prefs = await SharedPreferences.getInstance();
        await load({
          'hosts': prefs.getString('hosts')!,
          'forgottenHostIdentities': prefs.getString(
            'forgottenHostIdentities',
          )!,
        });

        expect(settings.hasIdentityFor(home), isFalse);
        expect(settings.forgottenIdentityFor(home), keyA);

        // TOFU must not blindly pin a forgotten host.
        await settings.pinIdentity(home, keyB);
        expect(settings.hasIdentityFor(home), isFalse);
      },
    );

    test(
      'confirmIdentity pins the pending key and clears forgotten state',
      () async {
        await load();
        await settings.pinIdentity(home, keyA);
        await settings.forgetIdentity(home);

        // Confirming with nothing pending pins nothing.
        await settings.confirmIdentity(home);
        expect(settings.hasIdentityFor(home), isFalse);

        settings.recordPendingIdentity(home, keyB);
        expect(settings.pendingIdentityFor(home), keyB);
        expect(settings.pendingQuarkIdFor(home), idB);

        await settings.confirmIdentity(home);

        expect(settings.pinnedIdentityFor(home), keyB);
        expect(settings.pinnedQuarkIdFor(home), idB);
        expect(settings.forgottenIdentityFor(home), isNull);
        expect(settings.pendingIdentityFor(home), isNull);
      },
    );

    test(
      'restoreForgottenIdentity re-pins when the exact old key returns',
      () async {
        await load();
        await settings.pinIdentity(home, keyA);
        await settings.forgetIdentity(home);

        expect(await settings.restoreForgottenIdentity(home, keyB), isFalse);
        expect(settings.hasIdentityFor(home), isFalse);

        expect(await settings.restoreForgottenIdentity(home, keyA), isTrue);
        expect(settings.pinnedIdentityFor(home), keyA);
        expect(settings.forgottenIdentityFor(home), isNull);
      },
    );

    test(
      'changeHostAddress replaces address, clears learned info, sets new pin',
      () async {
        await load();
        await settings.pinIdentity(home, keyA);
        await settings.setRemoteAddress(home, 'http://100.64.0.7:80');
        await settings.setSupportInfo(home, household: 'hh-1', nodeName: 'n-1');
        settings.recordIdentityMismatch(home, presentedId: idB);

        await settings.changeHostAddress(
          0,
          hostAddress: 'https://new-home.local',
          identityPublicKey: keyB,
        );

        expect(settings.hosts[0].name, 'Home');
        expect(settings.hosts[0].hostAddress, 'https://new-home.local');
        expect(settings.hosts[0].identityPublicKey, keyB);
        expect(settings.hosts[0].remoteAddress, isNull);
        expect(settings.hosts[0].household, isNull);
        expect(settings.identityChangedFor(home), isFalse);
        expect(settings.pinnedIdentityFor('https://new-home.local'), keyB);
      },
    );

    test(
      'removing a host drops its forgotten and pending identity state',
      () async {
        await load();
        await settings.pinIdentity(home, keyA);
        await settings.forgetIdentity(home);
        settings.recordPendingIdentity(home, keyB);

        await settings.removeHost(0);
        expect(settings.forgottenIdentityFor(home), isNull);
        expect(settings.pendingIdentityFor(home), isNull);
      },
    );
  });
}
