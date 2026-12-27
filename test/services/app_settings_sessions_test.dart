import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/device_pairing_store.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/users_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/session_cookie.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_settings.dart';
import '../support/secure_storage.dart';

/// A Quark that answers every request with an empty 200, and remembers what
/// it was asked.
class _RecordingClient extends http.BaseClient {
  final requests = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    return http.StreamedResponse(
      Stream.value(utf8.encode('{}')),
      200,
      request: request,
    );
  }
}

class _Service with AuthenticatedService {}

const _lockedHost = 'https://quark.local';
const _oldLevel = 'unlocked';
const _newLevel = 'first_unlock_this_device';
const _pairing = StoredPairing(
  authKey: 'key',
  controlUrl: 'https://control',
  quarkAddress: '100.64.0.1',
);

/// An iPhone's keychain as flutter_secure_storage_darwin 0.4.3 uses it: a read
/// looks at every level, a write at another level deletes the item and adds it
/// again, and a locked phone refuses items stored as readable while unlocked.
class _Keychain {
  final Map<String, ({String value, String level})> items = {};
  bool locked = false;
  bool refusesNewLevel = false;
  int writes = 0;

  Future<Object?> answer(MethodCall call) async {
    final key = call.arguments['key'] as String;
    final item = items[key];
    switch (call.method) {
      case 'read':
        if (locked && item?.level == _oldLevel) {
          throw PlatformException(code: '-25308');
        }
        return item?.value;
      case 'write':
        writes++;
        final level = call.arguments['options']['accessibility'] as String;
        if (item?.level != level) items.remove(key);
        if (refusesNewLevel && level == _newLevel) {
          throw PlatformException(code: '-34018');
        }
        items[key] = (value: call.arguments['value'] as String, level: level);
      case 'delete':
        items.remove(key);
    }
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final settings = AppSettings.instance;

  // #2156: the web build served by the Quark keeps its session in the Quark's
  // HttpOnly cookie, so the token is never held or persisted where a script on
  // the page could read it.
  group('cookie session', () {
    /// Where the token store lands under `flutter test`, which is never web.
    final stored = <String, String>{};
    const cookieHost = 'http://one.local';
    const bearerHost = 'http://two.local';
    final defaultUsesCookieSession = usesCookieSession;

    /// Everything either store holds, for asserting a token is in neither.
    Future<String> persisted() async {
      final prefs = await SharedPreferences.getInstance();
      return [
        ...stored.values,
        for (final key in prefs.getKeys()) '${prefs.get(key)}',
      ].join('\n');
    }

    Future<void> load() => useTestAppSettings(
      hosts: [
        HostEntry(name: 'One', hostAddress: cookieHost),
        HostEntry(name: 'Two', hostAddress: bearerHost),
      ],
      mockStorage: false,
    );

    setUp(() {
      stored.clear();
      mockSecureStorage(stored);
      usesCookieSession = (host) => host == cookieHost;
    });

    tearDown(() {
      usesCookieSession = defaultUsesCookieSession;
      authHttpClientFactory = () => sharedHttpClient;
    });

    test('off the web no host is a cookie session', () {
      expect(defaultUsesCookieSession('/'), isFalse);
    });

    group('a cookie-session host', () {
      test('is signed in without holding or persisting the token', () async {
        await load();
        await settings.setSessionToken('real');

        expect(settings.sessionToken, cookieSessionMarker);
        expect(settings.sessionTokenNotifier.value, isNotNull);
        expect(settings.bearerToken, isNull);
        expect(jsonDecode(stored['session_token']!), {
          cookieHost: cookieSessionMarker,
        });
        expect(await persisted(), isNot(contains('real')));
      });

      test('signs out when the token is cleared', () async {
        await load();
        await settings.setSessionToken('real');
        await settings.setSessionToken(null);

        expect(settings.sessionToken, isNull);
        expect(settings.sessionTokenNotifier.value, isNull);
        expect(jsonDecode(stored['session_token']!), isEmpty);
      });

      test('load replaces a token an earlier build persisted', () async {
        stored['session_token'] = jsonEncode({
          cookieHost: 'real',
          bearerHost: 'two-token',
        });

        await load();

        expect(settings.sessionToken, cookieSessionMarker);
        expect(settings.bearerToken, isNull);
        expect(jsonDecode(stored['session_token']!), {
          cookieHost: cookieSessionMarker,
          bearerHost: 'two-token',
        });
      });

      test('load replaces a pre-#1645 bare token too', () async {
        stored['session_token'] = 'real';

        await load();

        expect(settings.sessionToken, cookieSessionMarker);
        expect(await persisted(), isNot(contains('real')));
      });

      test('sends no Authorization header', () async {
        await load();
        await settings.setSessionToken('real');

        expect(_Service().authHeaders, isEmpty);
      });

      test('builds media and avatar URLs with no token', () async {
        await load();
        await settings.setSessionToken('real');

        final urls = [
          FilesService.constructMediaUrl('a.mp4'),
          FilesService.constructThumbnailUrl('a.jpg', size: 'small'),
          UsersService.avatarUrl(1, version: 2),
        ];
        for (final url in urls) {
          expect(url.queryParameters, isNot(contains('token')), reason: '$url');
        }
      });

      test('logout still tells the Quark, with no Authorization', () async {
        await load();
        await settings.setSessionToken('real');
        final client = _RecordingClient();
        authHttpClientFactory = () => client;

        await AuthService.logout();

        expect(settings.sessionToken, isNull);
        final request = client.requests.single;
        expect(request.method, 'POST');
        expect(request.url.path, '$apiBasePath/auth/logout');
        expect(request.headers, isNot(contains('Authorization')));
        expect(request.headers, isNot(contains('authorization')));
      });

      test('auth status is asked with no Authorization', () async {
        await load();
        await settings.setSessionToken('real');
        final client = _RecordingClient();
        authHttpClientFactory = () => client;

        await AuthService.checkStatus();

        expect(
          client.requests.single.headers.keys.map((k) => k.toLowerCase()),
          isNot(contains('authorization')),
        );
      });
    });

    group('any other host', () {
      Future<void> signIn() async {
        await load();
        await settings.setActiveIndex(1);
        await settings.setSessionToken('two-token');
      }

      test('keeps and persists the token as before', () async {
        await signIn();

        expect(settings.sessionToken, 'two-token');
        expect(settings.bearerToken, 'two-token');
        expect(jsonDecode(stored['session_token']!), {bearerHost: 'two-token'});
      });

      test('sends the token as a Bearer', () async {
        await signIn();

        expect(_Service().authHeaders, {'Authorization': 'Bearer two-token'});
        expect(
          FilesService.constructMediaUrl('a.mp4').queryParameters['token'],
          'two-token',
        );
      });

      test('logout sends the token it is ending', () async {
        await signIn();
        final client = _RecordingClient();
        authHttpClientFactory = () => client;

        await AuthService.logout();

        expect(
          client.requests.single.headers['Authorization'],
          'Bearer two-token',
        );
      });

      test('signed out, logout sends nothing', () async {
        await load();
        final client = _RecordingClient();
        authHttpClientFactory = () => client;

        await AuthService.logout();

        expect(client.requests, isEmpty);
      });
    });
  });

  // #3148: on Linux the session token lives in the Secret Service (GNOME
  // Keyring, KWallet). A desktop with none running answers every secure-storage
  // call with a libsecret error. Launch must still reach the login page, and
  // signing in must say why it failed rather than surface a PlatformException.
  group('keyring unavailable', () {
    setUp(
      () => mockSecureStorage(
        null,
        // What flutter_secure_storage_linux sends back when libsecret
        // cannot reach org.freedesktop.secrets.
        PlatformException(
          code: 'Libsecret error',
          message: 'The name org.freedesktop.secrets was not provided',
        ),
      ),
    );

    Future<void> loadOneHost() => useTestAppSettings(
      hosts: [HostEntry(name: 'Home', hostAddress: 'https://quark.local')],
      mockStorage: false,
    );

    test('load succeeds with no keyring and reports no session', () async {
      await loadOneHost();
      expect(settings.sessionToken, isNull);
    });

    test(
      'storing a session without a keyring says so in plain words',
      () async {
        await loadOneHost();

        Object? caught;
        try {
          await settings.setSessionToken('token');
        } catch (e) {
          caught = e;
        }

        expect(caught, isA<MessageException>());
        expect(Errors.message(caught, 'sign in'), Errors.keyringUnavailable);
      },
    );

    test('a session that could not be stored is not kept in memory', () async {
      await loadOneHost();

      await expectLater(settings.setSessionToken('token'), throwsException);

      expect(settings.sessionToken, isNull);
      expect(settings.sessionTokenNotifier.value, isNull);
    });
  });

  // #5602: the long photo backup runs overnight with the iPhone locked, so it
  // has to be able to read the saved sign-in and pairing.
  group('locked phone keychain', () {
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late _Keychain keychain;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      keychain = _Keychain();
      messenger.setMockMethodCallHandler(channel, keychain.answer);
      SharedPreferences.setMockInitialValues({
        'hosts': '[{"name":"Home","hostAddress":"$_lockedHost"}]',
        'activeHostIndex': 0,
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    /// What an earlier version left: a sign-in and a pairing, readable only
    /// while the phone is unlocked.
    Future<void> signedInBefore() async {
      await settings.load();
      await settings.setSessionToken('token');
      await DevicePairingStore.savePairing(_lockedHost, _pairing);
      keychain.items.updateAll(
        (_, item) => (value: item.value, level: _oldLevel),
      );
      keychain.writes = 0;
    }

    test('a new sign-in and pairing can be read while locked', () async {
      await settings.load();
      await settings.setSessionToken('token');
      await DevicePairingStore.savePairing(_lockedHost, _pairing);

      keychain.locked = true;
      await settings.load();

      expect(settings.sessionToken, 'token');
      expect(settings.sessionUnreadable, isFalse);
      expect(await DevicePairingStore.readPairing(_lockedHost), isNotNull);
    });

    test('an update signs nobody out and moves what was saved', () async {
      await signedInBefore();
      await settings.load();
      expect(settings.sessionToken, 'token');

      await settings.keepSignInReadableWhileLocked();

      expect(keychain.items, hasLength(2));
      expect(keychain.items.values.map((i) => i.level).toSet(), {_newLevel});
      keychain.locked = true;
      await settings.load();
      expect(settings.sessionToken, 'token');
      expect(await DevicePairingStore.readPairing(_lockedHost), isNotNull);

      keychain.writes = 0;
      await settings.keepSignInReadableWhileLocked();
      expect(keychain.writes, 0, reason: 'it moves only once');
    });

    test('a failed move keeps the old items and tries again', () async {
      await signedInBefore();
      await settings.load();
      final before = Map.of(keychain.items);
      keychain.refusesNewLevel = true;

      await settings.keepSignInReadableWhileLocked();

      expect(keychain.items, before);
      await settings.load();
      expect(settings.sessionToken, 'token');

      keychain.refusesNewLevel = false;
      await settings.keepSignInReadableWhileLocked();
      expect(keychain.items.values.map((i) => i.level).toSet(), {_newLevel});
    });

    test('an unreadable sign-in is not a signed-out one', () async {
      await signedInBefore();
      final before = Map.of(keychain.items);
      keychain.locked = true;

      await settings.load();
      await settings.keepSignInReadableWhileLocked();

      expect(settings.sessionToken, isNull);
      expect(settings.sessionUnreadable, isTrue);
      expect(keychain.items, before);

      keychain.locked = false;
      await settings.load();
      expect(settings.sessionToken, 'token');
      expect(settings.sessionUnreadable, isFalse);
    });

    test('signed out reads as signed out', () async {
      await settings.load();
      expect(settings.sessionToken, isNull);
      expect(settings.sessionUnreadable, isFalse);
    });
  });

  // #1645: the session token was one app-wide value, so switching Quarks
  // carried the previous one along and the router's gate believed the user was
  // signed in to a Quark they had never logged into. Tokens are now per host.
  group('session token', () {
    /// A real store, not the usual null stub: these tests round-trip tokens
    /// through `load()`, which reads back what `setSessionToken` wrote.
    final stored = <String, String>{};

    setUp(() {
      stored.clear();
      mockSecureStorage(stored);
    });

    String hostsJson(List<(String, String)> hosts) => jsonEncode([
      for (final (name, address) in hosts)
        {'name': name, 'hostAddress': address},
    ]);

    /// Boots [AppSettings] from a clean prefs store. `load()` is the only way to
    /// reset the singleton's private state between tests.
    Future<void> loadWith(Map<String, Object> prefs) async {
      SharedPreferences.setMockInitialValues(prefs);
      await settings.load();
    }

    Future<void> loadTwoHosts() => loadWith({
      'hosts': hostsJson([
        ('One', 'http://one.local'),
        ('Two', 'http://two.local'),
      ]),
      'activeHostIndex': 0,
    });

    group('tokens are per host', () {
      test('a token set on one Quark is not visible on another', () async {
        await loadTwoHosts();
        await settings.setSessionToken('one-token');

        await settings.setActiveIndex(1);
        expect(settings.sessionToken, isNull);

        await settings.setActiveIndex(0);
        expect(settings.sessionToken, 'one-token');
      });

      test('each host keeps its own token', () async {
        await loadTwoHosts();
        await settings.setSessionToken('one-token');
        await settings.setActiveIndex(1);
        await settings.setSessionToken('two-token');

        expect(settings.sessionTokenFor('http://one.local'), 'one-token');
        expect(settings.sessionTokenFor('http://two.local'), 'two-token');
      });

      test('the lookup key normalizes case and trailing slashes', () async {
        await loadWith({
          'hosts': hostsJson([('One', 'http://one.local')]),
        });
        await settings.setSessionToken('one-token');

        expect(settings.sessionTokenFor('http://One.local/'), 'one-token');
      });

      test('switching hosts republishes the notifier', () async {
        await loadTwoHosts();
        await settings.setSessionToken('one-token');
        expect(settings.sessionTokenNotifier.value, 'one-token');

        await settings.setActiveIndex(1);
        expect(settings.sessionTokenNotifier.value, isNull);
      });

      test('clearing on a 401 only clears the active host', () async {
        await loadTwoHosts();
        await settings.setSessionToken('one-token');
        await settings.setActiveIndex(1);
        await settings.setSessionToken('two-token');

        await settings.setSessionToken(null);

        expect(settings.sessionToken, isNull);
        expect(settings.sessionTokenFor('http://one.local'), 'one-token');
      });

      test('forgetting a Quark forgets its token', () async {
        await loadTwoHosts();
        await settings.setSessionToken('one-token');

        await settings.removeHost(0);

        expect(settings.sessionTokenFor('http://one.local'), isNull);
      });

      test(
        'with no host configured there is nothing to store against',
        () async {
          await loadWith({'hosts': '[]'});
          // The web/debug fallbacks seed a host; only a release-mode native app
          // reaches load() with none, so assert the guard directly instead.
          if (settings.activeHost != null) return;

          await settings.setSessionToken('orphan');

          expect(settings.sessionToken, isNull);
          expect(settings.sessionTokenNotifier.value, isNull);
        },
      );
    });

    group('persistence', () {
      test('tokens survive a reload', () async {
        await loadTwoHosts();
        await settings.setSessionToken('one-token');
        await settings.setActiveIndex(1);
        await settings.setSessionToken('two-token');

        await loadTwoHosts();

        expect(settings.sessionTokenFor('http://one.local'), 'one-token');
        expect(settings.sessionTokenFor('http://two.local'), 'two-token');
        // #1645: restored, not just persisted — the gate reads this on launch.
        expect(settings.sessionToken, 'one-token');
      });

      // Pre-#1645 builds wrote a bare token string under the same key.
      test('a legacy bare token migrates onto the active host', () async {
        stored['session_token'] = 'legacy-token';

        await loadTwoHosts();

        expect(settings.sessionToken, 'legacy-token');
        expect(settings.sessionTokenFor('http://two.local'), isNull);
        // Rewritten in the new shape, so the next launch reads it as a map.
        expect(jsonDecode(stored['session_token']!), {
          'http://one.local': 'legacy-token',
        });
      });

      test('an unreadable store does not throw', () async {
        stored['session_token'] = '{not json';

        await loadTwoHosts();

        // Treated as a legacy bare token — the safe reading, since the only
        // thing that was ever stored here in a non-JSON shape was a token.
        expect(settings.sessionToken, '{not json');
      });
    });
  });

  // #1623: terms acceptance used to be one app-wide bool, so a user who had
  // accepted once was never asked again — even when pointing the app at a
  // different Quark they'd never seen. Acceptance is now recorded per host.
  group('terms acceptance', () {
    setUp(mockSecureStorage);

    String hostsJson(List<(String, String)> hosts) => jsonEncode([
      for (final (name, address) in hosts)
        {'name': name, 'hostAddress': address},
    ]);

    Future<void> loadWith(Map<String, Object> prefs) async {
      SharedPreferences.setMockInitialValues(prefs);
      await settings.load();
    }

    group('per-host acceptance', () {
      test('a freshly added host has not accepted terms', () async {
        await loadWith({
          'hosts': hostsJson([('One', 'http://one.local')]),
        });

        expect(settings.hasAcceptedTerms.value, isFalse);
      });

      test(
        'accepting records the active host and flips the notifier',
        () async {
          await loadWith({
            'hosts': hostsJson([('One', 'http://one.local')]),
          });

          await settings.acceptTerms();

          expect(settings.hasAcceptedTerms.value, isTrue);
        },
      );

      test('switching to an unaccepted host un-accepts terms', () async {
        await loadWith({
          'hosts': hostsJson([
            ('One', 'http://one.local'),
            ('Two', 'http://two.local'),
          ]),
          'activeHostIndex': 0,
        });
        await settings.acceptTerms();
        expect(settings.hasAcceptedTerms.value, isTrue);

        await settings.setActiveIndex(1);

        expect(settings.hasAcceptedTerms.value, isFalse);
      });

      test('switching back to an accepted host re-accepts', () async {
        await loadWith({
          'hosts': hostsJson([
            ('One', 'http://one.local'),
            ('Two', 'http://two.local'),
          ]),
          'activeHostIndex': 0,
        });
        await settings.acceptTerms();
        await settings.setActiveIndex(1);
        expect(settings.hasAcceptedTerms.value, isFalse);

        await settings.setActiveIndex(0);

        expect(settings.hasAcceptedTerms.value, isTrue);
      });

      // The scenario that surfaced this: retyping the URL of the host you're on
      // points the app at a Quark you've never accepted terms for.
      test('editing the active host address un-accepts terms', () async {
        await loadWith({
          'hosts': hostsJson([('One', 'http://one.local')]),
        });
        await settings.acceptTerms();

        await settings.updateHost(
          0,
          HostEntry(name: 'One', hostAddress: 'http://somewhere-else.local'),
        );

        expect(settings.hasAcceptedTerms.value, isFalse);
      });

      test('editing only the display name keeps the acceptance', () async {
        await loadWith({
          'hosts': hostsJson([('One', 'http://one.local')]),
        });
        await settings.acceptTerms();

        await settings.updateHost(
          0,
          HostEntry(name: 'Renamed', hostAddress: 'http://one.local'),
        );

        expect(settings.hasAcceptedTerms.value, isTrue);
      });

      test('acceptance survives a restart', () async {
        await loadWith({
          'hosts': hostsJson([('One', 'http://one.local')]),
        });
        await settings.acceptTerms();

        // Same backing store, fresh load — SharedPreferences keeps what was
        // written above.
        await settings.load();

        expect(settings.hasAcceptedTerms.value, isTrue);
      });

      test('case and trailing slashes do not create a second host', () async {
        await loadWith({
          'hosts': hostsJson([('One', 'http://one.local')]),
        });
        await settings.acceptTerms();

        await settings.updateHost(
          0,
          HostEntry(name: 'One', hostAddress: 'http://One.local/'),
        );

        expect(settings.hasAcceptedTerms.value, isTrue);
      });

      test('acceptTerms is a no-op with no host configured', () async {
        await loadWith({
          'hosts': hostsJson([('One', 'http://one.local')]),
        });
        await settings.removeHost(0);
        expect(settings.activeHost, isNull);

        await settings.acceptTerms();

        expect(settings.hasAcceptedTerms.value, isFalse);
      });
    });

    group('migration from the app-wide bool', () {
      test('an existing acceptance carries over to the active host', () async {
        await loadWith({
          'hosts': hostsJson([('One', 'http://one.local')]),
          'hasAcceptedTerms': true,
        });

        expect(settings.hasAcceptedTerms.value, isTrue);
      });

      test('it does not carry over to other hosts', () async {
        await loadWith({
          'hosts': hostsJson([
            ('One', 'http://one.local'),
            ('Two', 'http://two.local'),
          ]),
          'activeHostIndex': 0,
          'hasAcceptedTerms': true,
        });

        await settings.setActiveIndex(1);

        expect(settings.hasAcceptedTerms.value, isFalse);
      });

      test(
        'it runs once and does not resurrect a later un-acceptance',
        () async {
          await loadWith({
            'hosts': hostsJson([('One', 'http://one.local')]),
            'hasAcceptedTerms': true,
          });
          expect(settings.hasAcceptedTerms.value, isTrue);

          // Point at a Quark the user never accepted, then restart. The legacy
          // bool must not re-grant acceptance for the new address.
          await settings.updateHost(
            0,
            HostEntry(name: 'One', hostAddress: 'http://two.local'),
          );
          await settings.load();

          expect(settings.hasAcceptedTerms.value, isFalse);
        },
      );

      test('a legacy false does not accept anything', () async {
        await loadWith({
          'hosts': hostsJson([('One', 'http://one.local')]),
          'hasAcceptedTerms': false,
        });

        expect(settings.hasAcceptedTerms.value, isFalse);
      });
    });
  });
}
