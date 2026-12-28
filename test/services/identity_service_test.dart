import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';
import 'package:quark/models/pairing_link.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/identity_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sodium/sodium_sumo.dart';

import '../support/auth_salt.dart';
import '../support/secure_storage.dart';

/// A fake Quark with a real libsodium Ed25519 identity keypair.
class _FakeIdentityQuark {
  _FakeIdentityQuark(this.sodium, {required int seedByte, this.name = 'Den'}) {
    final seed = sodium.secureCopy(
      Uint8List.fromList(List.filled(sodium.crypto.sign.seedBytes, seedByte)),
    );
    try {
      keyPair = sodium.crypto.sign.seedKeyPair(seed);
    } finally {
      seed.dispose();
    }
  }

  final SodiumSumo sodium;
  final String name;
  late final KeyPair keyPair;

  String get publicKeyBase64 => base64Encode(keyPair.publicKey);
  String get quarkId => quarkIdOf(keyPair.publicKey);

  Map<String, dynamic> signChallenge(
    String challengeParam, {
    bool tamperSignature = false,
    bool omitContext = false,
    String? overrideFingerprint,
  }) {
    final raw = Uint8List.fromList(
      base64Url.decode(base64Url.normalize(challengeParam)),
    );
    final message = omitContext ? raw : signedIdentityMessage(raw);
    final sig = sodium.crypto.sign.detached(
      message: message,
      secretKey: keyPair.secretKey,
    );
    if (tamperSignature) sig[0] ^= 0xff;
    return {
      'name': name,
      'publicKey': publicKeyBase64,
      'fingerprint': overrideFingerprint ?? quarkId,
      'signature': base64Encode(sig),
    };
  }

  void dispose() => keyPair.dispose();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SodiumSumo sodium;
  late _FakeIdentityQuark realQuark;
  late _FakeIdentityQuark impostor;
  final settings = AppSettings.instance;

  setUpAll(() async {
    sodium = (await AccountCrypto.load()).sodium;
    mockSecureStorage();
  });

  setUp(() async {
    realQuark = _FakeIdentityQuark(sodium, seedByte: 11, name: 'Home');
    impostor = _FakeIdentityQuark(sodium, seedByte: 22, name: 'Fake');
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'Home', 'hostAddress': 'http://home.local'},
      ]),
      'activeHostIndex': 0,
    });
    await settings.load();
    chatKeysOnSignIn =
        ({
          required password,
          phraseWrapKey,
          required sessionToken,
          authSalt,
        }) async => null;
  });

  tearDown(() {
    realQuark.dispose();
    impostor.dispose();
    authHttpClientFactory = () => sharedHttpClient;
    identityProbeHttpClientFactory = buildLocalTrustHttpClient;
  });

  group('Pairing link verification (criterion 1)', () {
    test('verifies fresh challenge, Quark ID and Ed25519 signature', () async {
      final challenges = <String>[];
      final client = MockClient((request) async {
        expect(request.url.path, '$apiBasePath/identity');
        expect(request.followRedirects, isFalse);
        final ch = request.url.queryParameters['challenge']!;
        challenges.add(ch);
        final decoded = base64Url.decode(base64Url.normalize(ch));
        expect(
          decoded.length,
          inInclusiveRange(
            quarkIdentityMinChallengeBytes,
            quarkIdentityMaxChallengeBytes,
          ),
        );
        expect(ch, isNot(contains('=')));
        return http.Response(jsonEncode(realQuark.signChallenge(ch)), 200);
      });

      final link = PairingLink(
        address: 'https://home.local',
        quarkId: realQuark.quarkId,
      );
      final verified = await IdentityService.verifyPairingLink(
        link,
        client: client,
      );
      final verifiedAgain = await IdentityService.verifyPairingLink(
        link,
        client: client,
      );

      expect(verified.publicKey, realQuark.publicKeyBase64);
      expect(verified.quarkId, realQuark.quarkId);
      expect(verified.name, 'Home');
      expect(verifiedAgain.quarkId, realQuark.quarkId);
      expect(
        challenges[0],
        isNot(challenges[1]),
        reason: 'each check sends a fresh random challenge',
      );
    });

    test('rejects mismatched Quark ID and names both IDs', () async {
      final client = MockClient((request) async {
        final ch = request.url.queryParameters['challenge']!;
        return http.Response(jsonEncode(impostor.signChallenge(ch)), 200);
      });

      final link = PairingLink(
        address: 'https://home.local',
        quarkId: realQuark.quarkId,
      );
      await expectLater(
        IdentityService.verifyPairingLink(link, client: client),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.pairingQuarkIdMismatch(
              expectedId: realQuark.quarkId,
              presentedId: impostor.quarkId,
            ),
          ),
        ),
      );
    });

    test('a Quark too old for the app is told apart from a 404', () async {
      hostAgeProbe = (_) async => true;
      addTearDown(() => hostAgeProbe = AuthService.isTooOld);
      await expectLater(
        IdentityService.verifyPairingLink(
          PairingLink(
            address: 'https://home.local',
            quarkId: realQuark.quarkId,
          ),
          client: MockClient((_) async => http.Response('{}', 404)),
        ),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.quarkTooOldForApp,
          ),
        ),
      );
    });

    test('rejects tampered signature, missing context, or 404', () async {
      hostAgeProbe = (_) async => false;
      addTearDown(() => hostAgeProbe = AuthService.isTooOld);
      final link = PairingLink(
        address: 'https://home.local',
        quarkId: realQuark.quarkId,
      );

      for (final mode in ['tamper', 'noContext', 'badFp', '404']) {
        final client = MockClient((request) async {
          final ch = request.url.queryParameters['challenge']!;
          return switch (mode) {
            'tamper' => http.Response(
              jsonEncode(realQuark.signChallenge(ch, tamperSignature: true)),
              200,
            ),
            'noContext' => http.Response(
              jsonEncode(realQuark.signChallenge(ch, omitContext: true)),
              200,
            ),
            'badFp' => http.Response(
              jsonEncode(
                realQuark.signChallenge(
                  ch,
                  overrideFingerprint: impostor.quarkId,
                ),
              ),
              200,
            ),
            _ => http.Response('{"error":"not found"}', 404),
          };
        });

        await expectLater(
          IdentityService.verifyPairingLink(link, client: client),
          throwsA(
            isA<MessageException>().having(
              (e) => e.message,
              'message',
              Errors.pairingQuarkIdFailed,
            ),
          ),
          reason: mode,
        );
      }
    });

    test(
      'savePairedQuarkHost saves new pin and refuses to overwrite a different pin',
      () async {
        final link = PairingLink(
          address: 'https://den.local',
          quarkId: realQuark.quarkId,
        );
        await IdentityService.savePairedQuarkHost(
          link,
          ServerIdentity(
            name: 'Den',
            publicKey: realQuark.publicKeyBase64,
            quarkId: realQuark.quarkId,
          ),
        );

        expect(settings.activeHost, 'https://den.local');
        expect(
          settings.pinnedIdentityFor('https://den.local'),
          realQuark.publicKeyBase64,
        );

        // A pairing link for the same address with a different Quark ID must not
        // silently overwrite the existing pin.
        await expectLater(
          IdentityService.savePairedQuarkHost(
            PairingLink(
              address: 'https://den.local',
              quarkId: impostor.quarkId,
            ),
            ServerIdentity(
              name: 'Fake',
              publicKey: impostor.publicKeyBase64,
              quarkId: impostor.quarkId,
            ),
          ),
          throwsA(
            isA<MessageException>().having(
              (e) => e.message,
              'message',
              Errors.pairingAlreadyPinned(
                expectedId: realQuark.quarkId,
                presentedId: impostor.quarkId,
              ),
            ),
          ),
        );
        expect(
          settings.pinnedIdentityFor('https://den.local'),
          realQuark.publicKeyBase64,
        );
      },
    );
  });

  group('TOFU and pre-sign-in checks (criteria 2, 3, 6)', () {
    MockClient makeSignInClient({
      required http.Response Function(http.Request request) onIdentity,
      required List<http.Request> seen,
    }) {
      return MockClient((request) async {
        seen.add(request);
        if (request.url.path == '$apiBasePath/identity') {
          return onIdentity(request);
        }
        if (request.url.path == '$apiBasePath/auth/salt') {
          return http.Response(
            jsonEncode({
              'salt': base64Encode(testAuthSalt),
              'legacy': false,
              'legacyRecovery': false,
            }),
            200,
          );
        }
        if (request.url.path == '$apiBasePath/auth/login') {
          return http.Response(
            jsonEncode({'token': 'tok', 'legacyRecovery': false}),
            200,
          );
        }
        return http.Response('{}', 404);
      });
    }

    test(
      'TOFU pins an unpinned typed host on first verified /identity',
      () async {
        final seen = <http.Request>[];
        authHttpClientFactory = () => makeSignInClient(
          seen: seen,
          onIdentity: (req) => http.Response(
            jsonEncode(
              realQuark.signChallenge(req.url.queryParameters['challenge']!),
            ),
            200,
          ),
        );

        expect(settings.hasIdentityFor('http://home.local'), isFalse);

        await AuthService.login(username: 'ada', password: 'password123');

        expect(
          settings.pinnedIdentityFor('http://home.local'),
          realQuark.publicKeyBase64,
        );
        expect(seen.map((r) => r.url.path).toList(), [
          '$apiBasePath/identity',
          '$apiBasePath/auth/salt',
          '$apiBasePath/auth/login',
        ]);
        for (final req in seen) {
          expect(req.followRedirects, isFalse, reason: req.url.path);
        }
      },
    );

    test('TOFU leaves a 404 older Quark unpinned and allows sign-in', () async {
      final seen = <http.Request>[];
      authHttpClientFactory = () => makeSignInClient(
        seen: seen,
        onIdentity: (_) => http.Response('{"error":"not found"}', 404),
      );

      await AuthService.login(username: 'ada', password: 'password123');

      expect(settings.hasIdentityFor('http://home.local'), isFalse);
      expect(seen.map((r) => r.url.path).toList(), [
        '$apiBasePath/identity',
        '$apiBasePath/auth/salt',
        '$apiBasePath/auth/login',
      ]);
    });

    test(
      'pinned host blocks sign-in on mismatch before /auth/salt and /auth/login',
      () async {
        await settings.pinIdentity(
          'http://home.local',
          realQuark.publicKeyBase64,
        );
        final seen = <http.Request>[];
        authHttpClientFactory = () => makeSignInClient(
          seen: seen,
          onIdentity: (req) => http.Response(
            jsonEncode(
              impostor.signChallenge(req.url.queryParameters['challenge']!),
            ),
            200,
          ),
        );

        await expectLater(
          AuthService.login(username: 'ada', password: 'password123'),
          throwsA(
            isA<ServerIdentityMismatchException>()
                .having((e) => e.expectedId, 'expectedId', realQuark.quarkId)
                .having((e) => e.presentedId, 'presentedId', impostor.quarkId),
          ),
        );

        expect(
          seen.map((r) => r.url.path).toList(),
          ['$apiBasePath/identity'],
          reason: 'neither /auth/salt nor /auth/login may be sent on mismatch',
        );
        expect(settings.identityChangedFor('http://home.local'), isTrue);
        expect(
          settings.identityMismatchIdFor('http://home.local'),
          impostor.quarkId,
        );

        // When the real Quark answers later, mismatch clears and sign-in works.
        seen.clear();
        authHttpClientFactory = () => makeSignInClient(
          seen: seen,
          onIdentity: (req) => http.Response(
            jsonEncode(
              realQuark.signChallenge(req.url.queryParameters['challenge']!),
            ),
            200,
          ),
        );
        await AuthService.login(username: 'ada', password: 'password123');
        expect(settings.identityChangedFor('http://home.local'), isFalse);
      },
    );

    test('pinned host blocks sign-in on 404 or invalid signature', () async {
      await settings.pinIdentity(
        'http://home.local',
        realQuark.publicKeyBase64,
      );

      for (final bad in ['404', 'badSig']) {
        final seen = <http.Request>[];
        authHttpClientFactory = () => makeSignInClient(
          seen: seen,
          onIdentity: (req) => bad == '404'
              ? http.Response('{"error":"not found"}', 404)
              : http.Response(
                  jsonEncode(
                    realQuark.signChallenge(
                      req.url.queryParameters['challenge']!,
                      tamperSignature: true,
                    ),
                  ),
                  200,
                ),
        );

        await expectLater(
          AuthService.login(username: 'ada', password: 'password123'),
          throwsA(isA<ServerIdentityVerificationException>()),
          reason: bad,
        );
        expect(seen.map((r) => r.url.path).toList(), ['$apiBasePath/identity']);
      }
    });

    test(
      'forgotten host holds new ID for review and blocks sign-in until confirmed',
      () async {
        await settings.pinIdentity(
          'http://home.local',
          realQuark.publicKeyBase64,
        );
        await settings.forgetIdentity('http://home.local');

        final seen = <http.Request>[];
        authHttpClientFactory = () => makeSignInClient(
          seen: seen,
          onIdentity: (req) => http.Response(
            jsonEncode(
              impostor.signChallenge(req.url.queryParameters['challenge']!),
            ),
            200,
          ),
        );

        await expectLater(
          AuthService.login(username: 'ada', password: 'password123'),
          throwsA(
            isA<ServerIdentityUnconfirmedException>().having(
              (e) => e.presentedId,
              'presentedId',
              impostor.quarkId,
            ),
          ),
        );
        expect(seen.map((r) => r.url.path).toList(), ['$apiBasePath/identity']);
        expect(
          settings.pendingIdentityFor('http://home.local'),
          impostor.publicKeyBase64,
        );
        expect(settings.hasIdentityFor('http://home.local'), isFalse);

        // Once confirmed, sign-in succeeds with the new pin.
        await settings.confirmIdentity('http://home.local');
        seen.clear();
        await AuthService.login(username: 'ada', password: 'password123');
        expect(
          settings.pinnedIdentityFor('http://home.local'),
          impostor.publicKeyBase64,
        );
      },
    );

    test(
      'sign-in requests do not follow HTTP redirects on real sockets (criterion 6)',
      () async {
        var redirectPath = '$apiBasePath/identity';
        var trappedHits = 0;

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        server.listen((req) async {
          if (req.uri.path == '/trapped') {
            trappedHits++;
            req.response
              ..statusCode = 200
              ..write('{"token":"stolen"}');
            await req.response.close();
            return;
          }
          if (req.uri.path == redirectPath) {
            req.response
              ..statusCode = HttpStatus.found
              ..headers.set(HttpHeaders.locationHeader, '/trapped');
            await req.response.close();
            return;
          }
          if (req.uri.path == '$apiBasePath/identity') {
            final ch = req.uri.queryParameters['challenge']!;
            req.response
              ..statusCode = 200
              ..write(jsonEncode(realQuark.signChallenge(ch)));
            await req.response.close();
            return;
          }
          if (req.uri.path == '$apiBasePath/auth/salt') {
            req.response
              ..statusCode = 200
              ..write(
                jsonEncode({
                  'salt': base64Encode(testAuthSalt),
                  'legacy': false,
                  'legacyRecovery': false,
                }),
              );
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final hostUrl = 'http://127.0.0.1:${server.port}';
        SharedPreferences.setMockInitialValues({
          'hosts': jsonEncode([
            {
              'name': 'Loopback',
              'hostAddress': hostUrl,
              'identityPublicKey': realQuark.publicKeyBase64,
            },
          ]),
          'activeHostIndex': 0,
        });
        await settings.load();

        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = previousOverrides);

        final realClient = IOClient(HttpClient());
        addTearDown(realClient.close);
        authHttpClientFactory = () => realClient;

        for (final path in [
          '$apiBasePath/identity',
          '$apiBasePath/auth/salt',
          '$apiBasePath/auth/login',
        ]) {
          redirectPath = path;
          await expectLater(
            AuthService.login(username: 'ada', password: 'password123'),
            throwsA(isA<SignInRedirectException>()),
            reason: '$path must not follow redirect',
          );
        }
        expect(
          trappedHits,
          0,
          reason: 'redirect destination must never be contacted',
        );
      },
    );
  });
}
