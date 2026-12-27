import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_settings.dart';
import '../support/secure_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final settings = AppSettings.instance;

  // #1623: the router gates the app behind terms acceptance, but only re-runs
  // its redirect when `refreshListenable` fires. `activeHost` had no notifier,
  // so connecting to a Quark for the first time didn't re-run the gate and the
  // terms page showed up late. Every path that changes `activeHost` must now
  // publish to [AppSettings.activeHostNotifier].
  group('activeHostNotifier', () {
    Future<void> clearHosts() async {
      while (settings.hosts.isNotEmpty) {
        await settings.removeHost(settings.hosts.length - 1);
      }
    }

    setUp(() async {
      mockSecureStorage();
      await clearHosts();
    });
    tearDown(clearHosts);

    test('fires when the first host is added', () async {
      final seen = <String?>[];
      void listener() => seen.add(settings.activeHostNotifier.value);
      settings.activeHostNotifier.addListener(listener);
      addTearDown(() => settings.activeHostNotifier.removeListener(listener));

      await settings.addHost(
        HostEntry(name: 'My Quark', hostAddress: 'http://quark.local'),
      );

      expect(seen, ['http://quark.local']);
      expect(settings.activeHostNotifier.value, settings.activeHost);
    });

    test('fires when the active host is switched', () async {
      await settings.addHost(
        HostEntry(name: 'One', hostAddress: 'http://one.local'),
      );
      await settings.addHost(
        HostEntry(name: 'Two', hostAddress: 'http://two.local'),
      );

      final seen = <String?>[];
      void listener() => seen.add(settings.activeHostNotifier.value);
      settings.activeHostNotifier.addListener(listener);
      addTearDown(() => settings.activeHostNotifier.removeListener(listener));

      await settings.setActiveIndex(0);

      expect(seen, ['http://one.local']);
    });

    test('fires when the active host is edited', () async {
      await settings.addHost(
        HostEntry(name: 'One', hostAddress: 'http://one.local'),
      );

      final seen = <String?>[];
      void listener() => seen.add(settings.activeHostNotifier.value);
      settings.activeHostNotifier.addListener(listener);
      addTearDown(() => settings.activeHostNotifier.removeListener(listener));

      await settings.updateHost(
        0,
        HostEntry(name: 'One', hostAddress: 'http://renamed.local'),
      );

      expect(seen, ['http://renamed.local']);
    });

    test('fires with null when the last host is removed', () async {
      await settings.addHost(
        HostEntry(name: 'One', hostAddress: 'http://one.local'),
      );

      final seen = <String?>[];
      void listener() => seen.add(settings.activeHostNotifier.value);
      settings.activeHostNotifier.addListener(listener);
      addTearDown(() => settings.activeHostNotifier.removeListener(listener));

      await settings.removeHost(0);

      expect(seen, [null]);
      expect(settings.activeHost, isNull);
    });

    test(
      'stays in sync with activeHost across a sequence of changes',
      () async {
        await settings.addHost(
          HostEntry(name: 'One', hostAddress: 'http://one.local'),
        );
        expect(settings.activeHostNotifier.value, settings.activeHost);

        await settings.addHost(
          HostEntry(name: 'Two', hostAddress: 'http://two.local'),
        );
        expect(settings.activeHostNotifier.value, settings.activeHost);

        await settings.setActiveIndex(0);
        expect(settings.activeHostNotifier.value, settings.activeHost);

        await settings.removeHost(0);
        expect(settings.activeHostNotifier.value, settings.activeHost);
      },
    );
  });

  // #2721: each saved Quark's self-signed certificate is pinned the first time
  // the app connects, a different one is refused after that, and forgetting
  // the pin lets a re-issued Quark be trusted again.
  group('certificate pinning', () {
    const home = 'https://home.local';
    const first = 'aa11';
    const other = 'bb22';

    setUp(mockSecureStorage);

    Future<void> load([Map<String, Object> extra = const {}]) =>
        useTestAppSettings(
          hosts: [
            HostEntry(name: 'Home', hostAddress: home),
            HostEntry(name: 'Cabin', hostAddress: 'https://192.168.1.9:8443'),
          ],
          preferences: extra,
          mockStorage: false,
        );

    Future<Map<String, dynamic>> stored() async {
      // The pin is written in the background of a synchronous callback.
      await pumpEventQueue();
      final prefs = await SharedPreferences.getInstance();
      return jsonDecode(prefs.getString('hostCertificates') ?? '{}')
          as Map<String, dynamic>;
    }

    test('the tunnel is held to the pin, and to the old one until a new '
        'certificate is trusted', () async {
      await load();
      expect(settings.tunnelCertificateFor(home), isEmpty);

      settings.trustCertificate(home, first);
      expect(settings.tunnelCertificateFor(home), first);

      await settings.forgetCertificate(home);
      settings.trustCertificate(home, other);
      expect(settings.tunnelCertificateFor(home), first);

      await settings.confirmCertificate(home);
      expect(settings.tunnelCertificateFor(home), other);
    });

    test('the first certificate a saved Quark presents is pinned', () async {
      await load();
      expect(settings.hasCertificateFor(home), isFalse);

      expect(settings.trustCertificate(home, first), isTrue);

      expect(settings.hasCertificateFor(home), isTrue);
      expect(await stored(), {'home.local:443': first});
    });

    test('the pinned certificate keeps being accepted', () async {
      await load();
      settings.trustCertificate(home, first);

      expect(settings.trustCertificate(home, first), isTrue);
      expect(settings.certificateChangedFor(home), isFalse);
    });

    test('a different certificate is refused and reported', () async {
      await load();
      settings.trustCertificate(home, first);
      var notified = 0;
      void listener() => notified++;
      settings.certificatesChanged.addListener(listener);
      addTearDown(() => settings.certificatesChanged.removeListener(listener));

      expect(settings.trustCertificate(home, other), isFalse);

      expect(settings.certificateChangedFor(home), isTrue);
      expect(notified, 1);
      expect(await stored(), {
        'home.local:443': first,
      }, reason: 'pin unchanged');
      expect(settings.trustCertificate(home, first), isTrue);
    });

    test('a pin survives a restart', () async {
      await load({
        'hostCertificates': jsonEncode({'home.local:443': first}),
      });

      expect(settings.trustCertificate(home, other), isFalse);
      expect(settings.trustCertificate(home, first), isTrue);
    });

    test('the pin follows the server, not the scheme or path', () async {
      await load();
      settings.trustCertificate(home, first);

      expect(
        settings.trustCertificate('wss://HOME.local$apiBasePath/events', other),
        isFalse,
      );
      expect(
        settings.trustCertificate('https://home.local:443/a.jpg', first),
        isTrue,
      );
    });

    test('another port on the same name is another server', () async {
      await load();
      settings.trustCertificate(home, first);

      expect(
        settings.trustCertificate('https://home.local:8443', other),
        isTrue,
      );
      expect(
        settings.hasCertificateFor('https://home.local:8443'),
        isFalse,
        reason: 'not saved, so nothing is pinned',
      );
    });

    test('an address that is not saved is accepted and never pinned', () async {
      await load();

      expect(settings.trustCertificate('https://new.local', first), isTrue);
      expect(settings.trustCertificate('https://new.local', other), isTrue);
      expect(await stored(), isEmpty);
    });

    group('after Forget certificate (#3182)', () {
      test('a new certificate is held for confirmation, not pinned', () async {
        await load();
        settings.trustCertificate(home, first);
        settings.trustCertificate(home, other);

        await settings.forgetCertificate(home);

        expect(settings.certificateChangedFor(home), isFalse);
        expect(settings.hasCertificateFor(home), isFalse);
        expect(settings.forgottenCertificateFor(home), first);
        expect(await stored(), isEmpty);

        expect(settings.trustCertificate(home, other), isFalse);
        expect(settings.pendingCertificateFor(home), other);
        expect(settings.hasCertificateFor(home), isFalse);
        expect(await stored(), isEmpty, reason: 'nothing is pinned blind');
      });

      test('confirming pins the certificate that was presented', () async {
        await load();
        settings.trustCertificate(home, first);
        await settings.forgetCertificate(home);
        settings.trustCertificate(home, other);

        await settings.confirmCertificate(home);

        expect(await stored(), {'home.local:443': other});
        expect(settings.pendingCertificateFor(home), isNull);
        expect(settings.forgottenCertificateFor(home), isNull);
        expect(settings.trustCertificate(home, other), isTrue);
        expect(settings.trustCertificate(home, first), isFalse);
      });

      test('confirming with nothing presented pins nothing', () async {
        await load();
        settings.trustCertificate(home, first);
        await settings.forgetCertificate(home);

        await settings.confirmCertificate(home);

        expect(await stored(), isEmpty);
        expect(settings.trustCertificate(home, other), isFalse);
      });

      test(
        'a restart does not turn the next certificate into a blind pin',
        () async {
          await load();
          settings.trustCertificate(home, first);
          await settings.forgetCertificate(home);

          await load({
            'hostCertificates': (await SharedPreferences.getInstance())
                .getString('hostCertificates')!,
            'forgottenHostCertificates': (await SharedPreferences.getInstance())
                .getString('forgottenHostCertificates')!,
          });

          expect(settings.trustCertificate(home, other), isFalse);
          expect(settings.pendingCertificateFor(home), other);
        },
      );

      test('the forgotten certificate itself is trusted again', () async {
        await load();
        settings.trustCertificate(home, first);
        await settings.forgetCertificate(home);

        expect(settings.trustCertificate(home, first), isTrue);
        expect(await stored(), {'home.local:443': first});
        expect(settings.forgottenCertificateFor(home), isNull);
      });

      test('removing the Quark drops what was forgotten', () async {
        await load();
        settings.trustCertificate(home, first);
        await settings.forgetCertificate(home);
        settings.trustCertificate(home, other);

        await settings.removeHost(0);
        await settings.addHost(HostEntry(name: 'Home', hostAddress: home));

        expect(settings.pendingCertificateFor(home), isNull);
        expect(settings.forgottenCertificateFor(home), isNull);
        expect(
          settings.trustCertificate(home, other),
          isTrue,
          reason: 'first use',
        );
      });
    });

    test('removing a Quark drops its pin', () async {
      await load();
      settings.trustCertificate(home, first);
      settings.trustCertificate('https://192.168.1.9:8443', other);

      await settings.removeHost(0);

      expect(await stored(), {'192.168.1.9:8443': other});
    });

    test(
      'renaming a saved Quark keeps its pin, a new address does not',
      () async {
        await load();
        settings.trustCertificate(home, first);

        await settings.updateHost(
          0,
          HostEntry(name: 'House', hostAddress: home),
        );
        expect(settings.trustCertificate(home, other), isFalse);

        await settings.updateHost(
          0,
          HostEntry(name: 'House', hostAddress: 'https://house.local'),
        );
        expect(await stored(), isEmpty);
        expect(settings.certificateChangedFor(home), isFalse);
      },
    );

    group('a host the TLS layer reports', () {
      test('is held to its own pin when it is a saved Quark', () async {
        await load();

        expect(
          settings.trustReportedCertificate('home.local', 443, first),
          isTrue,
        );
        expect(
          settings.trustReportedCertificate('home.local', 443, other),
          isFalse,
        );
        expect(settings.certificateChangedFor(home), isTrue);
      });

      test('is refused when nothing is pinned (#3182)', () async {
        await load();

        expect(
          settings.trustReportedCertificate('10.0.0.7', 443, other),
          isFalse,
        );
        expect(await stored(), isEmpty);
      });

      test(
        'is refused while the Quark in use is reached without a pin (#3182)',
        () async {
          await useTestAppSettings(
            hosts: [
              HostEntry(name: 'Home', hostAddress: 'http://home.local'),
              HostEntry(name: 'Cabin', hostAddress: 'https://192.168.1.9:8443'),
            ],
            mockStorage: false,
          );
          settings.trustCertificate('https://192.168.1.9:8443', first);

          expect(
            settings.trustReportedCertificate('10.0.0.7', 443, other),
            isFalse,
          );
          expect(
            settings.trustReportedCertificate('10.0.0.7', 443, first),
            isTrue,
            reason: 'a certificate some saved Quark is pinned to',
          );
        },
      );

      test(
        'must present a pinned certificate once the Quark in use has one',
        () async {
          await load();
          settings.trustCertificate(home, first);

          expect(
            settings.trustReportedCertificate('10.0.0.7', 443, first),
            isTrue,
          );
          expect(
            settings.trustReportedCertificate('10.0.0.7', 443, other),
            isFalse,
          );
          expect(await stored(), {'home.local:443': first});
        },
      );
    });

    group('Errors.message', () {
      test(
        'says the certificate changed once the Quark in use is refused',
        () async {
          await load();
          settings.trustCertificate(home, first);
          const handshake = HandshakeException('CERTIFICATE_VERIFY_FAILED');
          expect(Errors.message(handshake, 'sign in'), "Couldn't sign in.");

          settings.trustCertificate(home, other);

          expect(
            Errors.message(handshake, 'sign in'),
            Errors.certificateChanged,
          );
          expect(
            Errors.message(const ApiException(404), 'load the file'),
            isNot(Errors.certificateChanged),
            reason: 'an answer from the Quark is not a refused handshake',
          );
        },
      );

      test('asks for confirmation while a new certificate waits', () async {
        await load();
        settings.trustCertificate(home, first);
        await settings.forgetCertificate(home);
        settings.trustCertificate(home, other);

        expect(
          Errors.message(
            const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
            'sign in',
          ),
          Errors.certificateUnconfirmed,
        );
      });
    });

    // #2345: a connect QR code carries the certificate, pinned before the app
    // first connects rather than trusted on first use.
    group('a certificate from a connect code', () {
      const added = 'https://den.local';

      test('is pinned before the new Quark is published', () async {
        await load();
        String? pinnedWhenPublished;
        void listener() =>
            pinnedWhenPublished = settings.pinnedCertificateFor(added);
        settings.activeHostNotifier.addListener(listener);
        addTearDown(() => settings.activeHostNotifier.removeListener(listener));

        await settings.addHost(
          HostEntry(name: 'Den', hostAddress: added),
          certificateSha256: 'AA11',
        );

        expect(pinnedWhenPublished, first);
        expect(settings.trustCertificate(added, other), isFalse);
        expect(settings.trustCertificate(added, first), isTrue);
        expect((await stored())['den.local:443'], first);
      });

      test('does not replace a pin a saved Quark already has', () async {
        await load();
        settings.trustCertificate(home, first);

        await settings.pinCertificate(home, other);

        expect(settings.pinnedCertificateFor(home), first);
      });

      test('pins a saved Quark that has none yet', () async {
        await load();

        await settings.pinCertificate(home, first);

        expect(settings.pinnedCertificateFor(home), first);
        expect(settings.trustCertificate(home, other), isFalse);
      });

      test('pins nothing for an address that is not saved', () async {
        await load();

        await settings.pinCertificate('https://elsewhere.local', first);

        expect(settings.hasCertificateFor('https://elsewhere.local'), isFalse);
      });
    });
  });

  // #4873: server identity pinning on HostEntry and explicit re-pairing state
  // (forgetIdentity / confirmIdentity / changeHostAddress), modeled on #3182.
  group('identity pinning', () {
    const home = 'https://home.local';
    const cabin = 'https://cabin.local';
    final keyA = base64Encode(Uint8List.fromList(List.filled(32, 1)));
    final keyB = base64Encode(Uint8List.fromList(List.filled(32, 2)));
    final idA = quarkIdFromPublicKeyBase64(keyA)!;
    final idB = quarkIdFromPublicKeyBase64(keyB)!;

    setUp(mockSecureStorage);

    Future<void> load([Map<String, Object> extra = const {}]) =>
        useTestAppSettings(
          hosts: [
            HostEntry(name: 'Home', hostAddress: home),
            HostEntry(name: 'Cabin', hostAddress: cabin),
          ],
          preferences: extra,
          mockStorage: false,
        );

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
          await settings.setSupportInfo(
            home,
            household: 'hh-1',
            nodeName: 'n-1',
          );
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
  });

  // #2344: a renamed Quark stops answering to its old `.local` name, so the
  // app moves its saved address. Everything kept per host is keyed by that
  // address, and the router watches the session token, so the move has to
  // carry all of it across without the token ever reading null.
  group('moveHost', () {
    final stored = <String, String>{};

    setUp(() async {
      stored.clear();
      await useTestAppSettings(
        hosts: [
          HostEntry(
            name: 'Home',
            hostAddress: 'https://quark.local',
            remoteAddress: 'https://home.example.ts.net',
          ),
          HostEntry(name: 'Other', hostAddress: 'https://other.local'),
        ],
        sessionToken: 'home-token',
        username: 'alice',
        secureStorage: stored,
      );
      await settings.acceptTerms();
      await settings.welcomeNewOwner();
    });

    test(
      'the address moves and the entry keeps its name and remote address',
      () async {
        await settings.moveHost('https://quark.local', 'https://kitchen.local');

        expect(settings.activeHost, 'https://kitchen.local');
        expect(settings.activeHostNotifier.value, 'https://kitchen.local');
        expect(settings.activeHostEntry?.name, 'Home');
        expect(
          settings.activeHostEntry?.remoteAddress,
          'https://home.example.ts.net',
        );
        expect(settings.hosts.map((host) => host.hostAddress), [
          'https://kitchen.local',
          'https://other.local',
        ]);
      },
    );

    test('the session, username, terms and welcome move with it', () async {
      await settings.moveHost('https://quark.local', 'https://kitchen.local');

      expect(settings.sessionToken, 'home-token');
      expect(settings.username, 'alice');
      expect(settings.hasAcceptedTerms.value, isTrue);
      expect(settings.filesWelcome.value, FilesWelcome.newOwner);
      expect(settings.sessionTokenFor('https://quark.local'), isNull);
      expect(settings.usernameFor('https://quark.local'), isNull);
    });

    test('the session token never reads null on the way', () async {
      final seen = <String?>[];
      void record() => seen.add(settings.sessionTokenNotifier.value);
      settings.sessionTokenNotifier.addListener(record);
      settings.activeHostNotifier.addListener(record);
      addTearDown(() {
        settings.sessionTokenNotifier.removeListener(record);
        settings.activeHostNotifier.removeListener(record);
      });

      await settings.moveHost('https://quark.local', 'https://kitchen.local');

      expect(seen, isNotEmpty);
      expect(seen, everyElement('home-token'));
    });

    test('the move survives a restart', () async {
      await settings.moveHost('https://quark.local', 'https://kitchen.local');
      await settings.load();

      expect(settings.activeHost, 'https://kitchen.local');
      expect(settings.sessionToken, 'home-token');
      expect(settings.username, 'alice');
      expect(settings.hasAcceptedTerms.value, isTrue);
      expect(settings.filesWelcome.value, FilesWelcome.newOwner);
    });

    test('an address nothing is saved under changes nothing', () async {
      await settings.moveHost('https://attic.local', 'https://kitchen.local');

      expect(settings.hosts.map((host) => host.hostAddress), [
        'https://quark.local',
        'https://other.local',
      ]);
      expect(settings.sessionToken, 'home-token');
    });

    test(
      'a Quark that is not the active one moves without taking over',
      () async {
        await settings.moveHost('https://other.local', 'https://attic.local');

        expect(settings.activeHost, 'https://quark.local');
        expect(settings.sessionToken, 'home-token');
        expect(settings.hosts[1].hostAddress, 'https://attic.local');
      },
    );
  });
}
