import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/models/user_account.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/users_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/auth_salt.dart';

/// The admin account routes the Users page calls (#1662, #1908), and which
/// refusals get the app's copy rather than the Quark's.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final requests = <http.Request>[];

  /// Answers every request with [status] and [body], recording it.
  void answer(int status, Object body) {
    resetSharedHttpClient();
    sharedHttpClientFactory = () => AuthSaltClient(
      MockClient((request) async {
        requests.add(request);
        return http.Response(jsonEncode(body), status);
      }),
    );
  }

  setUp(requests.clear);
  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  test('lists every account, pending requests included', () async {
    answer(200, [
      {
        'id': 1,
        'username': 'ada',
        'isAdmin': true,
        'status': 'active',
        'createdAt': '2026-09-01T12:00:00Z',
      },
      {
        'id': 2,
        'username': 'cy',
        'isAdmin': false,
        'status': 'pending',
        'createdAt': '2026-09-02T12:00:00Z',
        'shortRecoveryPhrase': true,
      },
    ]);

    final users = await UsersService.list();

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/admin/users');
    expect(users.map((u) => u.username), ['ada', 'cy']);
    expect(users.first.isAdmin, isTrue);
    expect(users.first.createdAt, DateTime.utc(2026, 9, 1, 12));
    expect(users.last.status, UserAccount.pending);
    // Missing reads as false; the Quark sets it for a short phrase (#3183).
    expect(users.first.shortRecoveryPhrase, isFalse);
    expect(users.last.shortRecoveryPhrase, isTrue);
    // Omitted apps defaults to all grantable apps (#4118).
    expect(users.first.apps, GrantableApp.allIds);
    expect(GrantableApp.allIds, AppId.all);
  });

  test(
    'list parses explicit app subsets and empty app lists (#4118)',
    () async {
      answer(200, [
        {
          'id': 1,
          'username': 'ada',
          'isAdmin': true,
          'status': 'active',
          'apps': ['files', 'chat'],
        },
        {
          'id': 2,
          'username': 'restricted',
          'isAdmin': false,
          'status': 'active',
          'apps': <String>[],
        },
      ]);

      final users = await UsersService.list();

      expect(users.first.apps, ['files', 'chat']);
      expect(users.last.apps, isEmpty);
    },
  );

  for (final (name, call, path) in [
    ('promotes', UsersService.promote, '$apiBasePath/admin/promote/bob.smith'),
    ('approves', UsersService.approve, '$apiBasePath/admin/approve/bob.smith'),
    ('denies', UsersService.deny, '$apiBasePath/admin/deny/bob.smith'),
    ('turns off', UsersService.disable, '$apiBasePath/admin/disable/bob.smith'),
    ('turns on', UsersService.enable, '$apiBasePath/admin/enable/bob.smith'),
  ]) {
    test('$name through the account route', () async {
      answer(200, {});

      await call('bob.smith');

      expect(requests.single.method, 'PUT');
      expect(requests.single.url.path, path);
    });
  }

  test('a 409 from demote is the last-admin sentence', () async {
    answer(409, {'error': 'this Quark needs at least one active admin'});

    await expectLater(
      UsersService.demote('ada'),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          Errors.lastAdmin,
        ),
      ),
    );
    expect(requests.single.url.path, '$apiBasePath/admin/demote/ada');
  });

  test("a refusal the Quark explains passes the Quark's text on", () async {
    answer(404, {'error': 'no account request has that username'});

    await expectLater(
      UsersService.approve('nobody'),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          'no account request has that username',
        ),
      ),
    );
  });

  test('a 403 reads as a permission failure, not the Quark text', () async {
    answer(403, {'error': 'admin access required'});

    await expectLater(
      UsersService.list(),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 403)),
    );
  });

  test(
    'saves the access-requests setting and returns what was saved',
    () async {
      answer(200, {'enabled': false});

      final saved = await UsersService.setAccessRequestsEnabled(false);

      expect(saved, isFalse);
      final request = requests.single;
      expect(request.method, 'PUT');
      expect(request.url.path, '$apiBasePath/settings/access-requests');
      expect(jsonDecode(request.body), {'enabled': false});
    },
  );

  test('creates an account', () async {
    answer(201, {
      'id': 5,
      'username': 'bob',
      'isAdmin': false,
      'status': 'active',
      'createdAt': '2026-09-14T12:00:00Z',
    });

    final created = await UsersService.create(
      username: 'bob',
      password: 'hunter2hunter2',
    );

    expect(created.username, 'bob');
    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.url.path, '$apiBasePath/admin/users');
    // #2430: the auth key derived from the password, never the password.
    expect(jsonDecode(request.body), {
      'username': 'bob',
      'authKey': await testAuthKey('hunter2hunter2'),
    });
  });

  test(
    'creates an account with explicit granted apps including empty (#4118)',
    () async {
      answer(201, {
        'id': 6,
        'username': 'chatter',
        'isAdmin': false,
        'status': 'active',
        'apps': ['chat'],
      });

      final created = await UsersService.create(
        username: 'chatter',
        password: 'hunter2hunter2',
        apps: const ['chat'],
      );

      expect(created.apps, ['chat']);
      expect(jsonDecode(requests.single.body), {
        'username': 'chatter',
        'authKey': await testAuthKey('hunter2hunter2'),
        'apps': ['chat'],
      });

      requests.clear();
      answer(201, {
        'id': 7,
        'username': 'none',
        'isAdmin': false,
        'status': 'active',
        'apps': <String>[],
      });
      final empty = await UsersService.create(
        username: 'none',
        password: 'hunter2hunter2',
        apps: const [],
      );
      expect(empty.apps, isEmpty);
      expect((jsonDecode(requests.single.body) as Map)['apps'], isEmpty);
    },
  );

  test(
    'approves a request with granted apps and handles 400 (#4118)',
    () async {
      answer(200, {});

      await UsersService.approve('bob.smith', apps: const ['photos', 'chat']);

      expect(requests.single.method, 'PUT');
      expect(requests.single.url.path, '$apiBasePath/admin/approve/bob.smith');
      expect(requests.single.headers['content-type'], 'application/json');
      expect(jsonDecode(requests.single.body), {
        'apps': ['photos', 'chat'],
      });

      requests.clear();
      answer(400, {'error': 'unknown app id'});
      await expectLater(
        UsersService.approve('bob.smith', apps: const ['bogus']),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            'unknown app id',
          ),
        ),
      );
    },
  );

  test(
    'setApps without apps sends only the landing app, so a follower keeps following (#5132)',
    () async {
      answer(200, {
        'apps': ['files', 'vault'],
        'appsCustomized': false,
        'landingApp': 'vault',
      });

      final saved = await UsersService.setApps(
        'bob',
        null,
        updateLandingApp: true,
        landingApp: 'vault',
      );

      expect(saved, ['files', 'vault']);
      expect(requests.single.method, 'PUT');
      expect(jsonDecode(requests.single.body), {'landingApp': 'vault'});
    },
  );

  test('replaces an account granted apps through setApps (#4118)', () async {
    answer(200, {
      'apps': ['files', 'vault'],
    });

    final saved = await UsersService.setApps('bob.smith', const [
      'vault',
      'files',
    ]);

    expect(saved, ['files', 'vault']);
    expect(requests.single.method, 'PUT');
    expect(requests.single.url.path, '$apiBasePath/admin/users/bob.smith/apps');
    expect(requests.single.headers['content-type'], 'application/json');
    expect(jsonDecode(requests.single.body), {
      'apps': ['vault', 'files'],
    });

    requests.clear();
    answer(200, {'apps': <String>[]});
    expect(await UsersService.setApps('bob.smith', const []), isEmpty);
    expect(jsonDecode(requests.single.body), {'apps': <String>[]});

    requests.clear();
    answer(400, {'error': 'unknown app id'});
    await expectLater(
      UsersService.setApps('bob.smith', const ['bogus']),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          'unknown app id',
        ),
      ),
    );
  });

  // #5132: the Quark-wide default apps and putting an account back on them.
  test('reads and saves the default apps', () async {
    answer(200, {
      'apps': ['files', 'chat'],
    });
    expect(await UsersService.defaultApps(), ['files', 'chat']);
    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/admin/apps/default');

    requests.clear();
    answer(200, {
      'apps': ['files', 'vault'],
    });
    expect(await UsersService.setDefaultApps(const ['vault', 'files']), [
      'files',
      'vault',
    ]);
    expect(requests.single.method, 'PUT');
    expect(requests.single.url.path, '$apiBasePath/admin/apps/default');
    expect(jsonDecode(requests.single.body), {
      'apps': ['vault', 'files'],
    });
  });

  test('resets an account to the default apps', () async {
    answer(200, {'apps': <String>[], 'appsCustomized': false});

    await UsersService.resetApps('bob.smith');

    expect(requests.single.method, 'DELETE');
    expect(requests.single.url.path, '$apiBasePath/admin/users/bob.smith/apps');
  });

  test('reads appsCustomized, false when an older Quark leaves it out', () {
    expect(
      UserAccount.fromJson(const {
        'username': 'a',
        'appsCustomized': true,
      }).appsCustomized,
      isTrue,
    );
    expect(
      UserAccount.fromJson(const {'username': 'b'}).appsCustomized,
      isFalse,
    );
  });

  test("a taken username passes the Quark's text on", () async {
    answer(409, {'error': 'that username is taken'});

    await expectLater(
      UsersService.create(username: 'bob', password: 'hunter2hunter2'),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          'that username is taken',
        ),
      ),
    );
  });

  test('deletes and reports how many owner rows moved', () async {
    answer(200, {'ownerRowsReassigned': 3});

    expect(await UsersService.delete('bob'), 3);
    expect(requests.single.method, 'DELETE');
    expect(requests.single.url.path, '$apiBasePath/admin/users/bob');
  });

  for (final (name, call) in [
    ('turning off', UsersService.disable),
    ('deleting', UsersService.delete),
  ]) {
    test('a 409 from $name is the last-admin sentence', () async {
      answer(409, {'error': 'this Quark needs at least one active admin'});

      await expectLater(
        call('ada'),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.lastAdmin,
          ),
        ),
      );
    });
  }

  test("acting on your own account passes the Quark's text on", () async {
    answer(400, {'error': 'use Settings to change your own account'});

    await expectLater(
      UsersService.disable('ada'),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          'use Settings to change your own account',
        ),
      ),
    );
  });

  test('reads the access-requests setting from the auth status', () async {
    answer(200, {'setup': true, 'accessRequestsEnabled': true});

    expect(await UsersService.accessRequestsEnabled(), isTrue);
    expect(requests.single.url.path, '$apiBasePath/auth/status');
  });

  group('profile pictures', () {
    test('avatarUrl carries the version and nothing else when signed out', () {
      final url = UsersService.avatarUrl(4, version: 1790000000000);
      expect(url.path, '$apiBasePath/users/4/avatar');
      expect(url.queryParameters['v'], '1790000000000');
      expect(
        UsersService.avatarUrl(4).queryParameters.containsKey('v'),
        isFalse,
      );
    });

    test('setAvatar streams a multipart PUT and returns the version', () async {
      final sent = <http.BaseRequest>[];
      resetSharedHttpClient();
      sharedHttpClientFactory = () =>
          MockClient.streaming((request, body) async {
            sent.add(request);
            await body.drain<void>();
            return http.StreamedResponse(
              Stream.value(utf8.encode('{"avatarUpdatedAt":1790000000000}')),
              200,
            );
          });

      final version = await UsersService.setAvatar(
        bytes: Stream.value([1, 2, 3]),
        length: 3,
        filename: 'me.jpg',
      );

      expect(version, 1790000000000);
      expect(sent.single.method, 'PUT');
      expect(sent.single.url.path, '$apiBasePath/users/me/avatar');
      expect(
        sent.single.headers['content-type'],
        startsWith('multipart/form-data'),
      );
    });

    test('a refused upload reads as the picture copy', () async {
      answer(413, {'error': 'the picture is larger than 10 MiB'});
      Object? error;
      try {
        await UsersService.setAvatar(
          bytes: Stream.value([1]),
          length: 1,
          filename: 'big.jpg',
        );
      } catch (e) {
        error = e;
      }
      expect(
        Errors.avatar(error, 'change your picture'),
        Errors.avatarTooLarge,
      );

      answer(400, {'error': 'the upload is not a supported image'});
      try {
        await UsersService.setAvatar(
          bytes: Stream.value([1]),
          length: 1,
          filename: 'notes.pdf',
        );
      } catch (e) {
        error = e;
      }
      expect(
        Errors.avatar(error, 'change your picture'),
        Errors.avatarNotImage,
      );
    });

    test('an oversize file is refused before anything is sent', () async {
      answer(200, {'avatarUpdatedAt': 1});
      await expectLater(
        UsersService.setAvatar(
          bytes: const Stream.empty(),
          length: UsersService.maxAvatarBytes + 1,
          filename: 'huge.jpg',
        ),
        throwsA(isA<MessageException>()),
      );
      expect(requests, isEmpty);
    });

    test('removeAvatar sends a DELETE', () async {
      resetSharedHttpClient();
      sharedHttpClientFactory = () => MockClient((request) async {
        requests.add(request);
        return http.Response('', 204);
      });

      await UsersService.removeAvatar();

      expect(requests.single.method, 'DELETE');
      expect(requests.single.url.path, '$apiBasePath/users/me/avatar');
    });
  });

  group('landingApp (#4120)', () {
    tearDown(() => AppSettings.instance.clearLandingApp());

    test('parses landingApp from list, create, approve, and setApps', () async {
      answer(200, [
        {
          'id': 1,
          'username': 'ada',
          'isAdmin': true,
          'status': 'active',
          'landingApp': 'chat',
        },
        {
          'id': 2,
          'username': 'bob',
          'isAdmin': false,
          'status': 'active',
          'landingApp': null,
        },
      ]);
      final users = await UsersService.list();
      expect(users.first.landingApp, 'chat');
      expect(users.last.landingApp, isNull);

      requests.clear();
      answer(201, {
        'id': 3,
        'username': 'cy',
        'isAdmin': false,
        'status': 'active',
        'apps': ['files', 'chat'],
        'landingApp': 'chat',
      });
      final created = await UsersService.create(
        username: 'cy',
        password: 'hunter2hunter2',
        apps: const ['files', 'chat'],
        landingApp: 'chat',
      );
      expect(created.landingApp, 'chat');
      expect(jsonDecode(requests.single.body), {
        'username': 'cy',
        'authKey': await testAuthKey('hunter2hunter2'),
        'apps': ['files', 'chat'],
        'landingApp': 'chat',
      });

      requests.clear();
      answer(200, {});
      await UsersService.approve(
        'cy',
        apps: const ['files', 'photos'],
        landingApp: 'photos',
      );
      expect(jsonDecode(requests.single.body), {
        'apps': ['files', 'photos'],
        'landingApp': 'photos',
      });

      // Omitting updateLandingApp omits landingApp; updateLandingApp: true sends it.
      requests.clear();
      answer(200, {
        'apps': ['files', 'chat'],
      });
      await UsersService.setApps('cy', const ['files', 'chat']);
      expect(
        (jsonDecode(requests.single.body) as Map).containsKey('landingApp'),
        isFalse,
      );

      requests.clear();
      answer(200, {
        'apps': ['files', 'chat'],
        'landingApp': null,
      });
      await UsersService.setApps(
        'cy',
        const ['files', 'chat'],
        updateLandingApp: true,
        landingApp: null,
      );
      expect(jsonDecode(requests.single.body), {
        'apps': ['files', 'chat'],
        'landingApp': null,
      });

      requests.clear();
      answer(200, {
        'apps': ['files', 'chat'],
        'landingApp': 'chat',
      });
      await UsersService.setApps(
        'cy',
        const ['files', 'chat'],
        updateLandingApp: true,
        landingApp: 'chat',
      );
      expect(jsonDecode(requests.single.body), {
        'apps': ['files', 'chat'],
        'landingApp': 'chat',
      });
    });

    test(
      'setMyLandingApp sends PUT, updates AppSettings, and surfaces 400',
      () async {
        answer(200, {'landingApp': 'chat'});
        expect(await UsersService.setMyLandingApp('chat'), 'chat');
        expect(requests.single.method, 'PUT');
        expect(requests.single.url.path, '$apiBasePath/users/me/landing-app');
        expect(jsonDecode(requests.single.body), {'landingApp': 'chat'});
        expect(AppSettings.instance.landingApp.value, 'chat');

        requests.clear();
        answer(200, {'landingApp': null});
        expect(await UsersService.setMyLandingApp(null), isNull);
        expect(jsonDecode(requests.single.body), {'landingApp': null});
        expect(AppSettings.instance.landingApp.value, isNull);

        requests.clear();
        answer(400, {'error': 'app is not enabled on your account'});
        await expectLater(
          UsersService.setMyLandingApp('vault'),
          throwsA(
            isA<MessageException>().having(
              (e) => e.message,
              'message',
              'app is not enabled on your account',
            ),
          ),
        );
      },
    );
  });

  group('pinnedApps (#4662)', () {
    tearDown(() => AppSettings.instance.clearPinnedApps());

    test('parses pinnedApps from list and defaults omitted to empty', () async {
      answer(200, [
        {
          'id': 1,
          'username': 'ada',
          'isAdmin': true,
          'status': 'active',
          'pinnedApps': ['photos', 'chat'],
        },
        {'id': 2, 'username': 'bob', 'isAdmin': false, 'status': 'active'},
      ]);

      final users = await UsersService.list();
      expect(users.first.pinnedApps, ['photos', 'chat']);
      expect(users.last.pinnedApps, isEmpty);
    });

    test(
      'setMyPinnedApps sends PUT, updates AppSettings, and surfaces 400',
      () async {
        answer(200, {
          'pinnedApps': ['photos', 'chat'],
        });
        expect(await UsersService.setMyPinnedApps(const ['photos', 'chat']), [
          'photos',
          'chat',
        ]);
        expect(requests.single.method, 'PUT');
        expect(requests.single.url.path, '$apiBasePath/users/me/landing-app');
        expect(jsonDecode(requests.single.body), {
          'pinnedApps': ['photos', 'chat'],
        });
        expect(AppSettings.instance.pinnedApps.value, ['photos', 'chat']);

        requests.clear();
        answer(200, {'pinnedApps': <String>[]});
        expect(await UsersService.setMyPinnedApps(const []), isEmpty);
        expect(jsonDecode(requests.single.body), {'pinnedApps': <String>[]});
        expect(AppSettings.instance.pinnedApps.value, isEmpty);

        requests.clear();
        answer(400, {'error': 'app is not enabled on your account'});
        await expectLater(
          UsersService.setMyPinnedApps(const ['vault']),
          throwsA(
            isA<MessageException>().having(
              (e) => e.message,
              'message',
              'app is not enabled on your account',
            ),
          ),
        );
      },
    );
  });
}
