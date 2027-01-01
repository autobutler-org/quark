// cspell:ignore EFGH IJKL MNOP
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/widgets/system/people_tab.dart';
import 'package:quark/widgets/users/household_sheet_dialog_host.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/auth_salt.dart';
import '../../support/fake_events_channel.dart';
import '../../support/secure_storage.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;
import '../../support/text_scale.dart';

/// System's People tab (#4152), which was the Users page: the requests, the
/// accounts, the groups (#1910) and the recent decisions on requests (#2730),
/// in one list.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(ChatCrypto.load);

  setUp(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      final Object? body = switch (request.url.path) {
        '$apiBasePath/admin/users' => [
          {'id': 1, 'username': 'ada', 'isAdmin': true, 'status': 'active'},
        ],
        '$apiBasePath/auth/status' => {
          'setup': true,
          'accessRequestsEnabled': true,
        },
        '$apiBasePath/admin/groups' => [
          {'id': 1, 'name': 'everyone', 'builtin': true, 'members': []},
          {
            'id': 2,
            'name': 'Family',
            'builtin': false,
            'members': [
              {'id': 1, 'username': 'ada'},
            ],
          },
        ],
        '$apiBasePath/admin/account-requests/history' => [
          {
            'username': 'eli',
            'outcome': 'denied',
            'decidedBy': 'ada',
            'decidedAt': DateTime.now().toUtc().toIso8601String(),
          },
        ],
        '$apiBasePath/admin/activity' => {
          'events': [
            {
              'id': 4,
              'occurredAt': DateTime.now().toUtc().toIso8601String(),
              'actor': 'ada',
              'target': 'eli',
              'action': 'account.denied',
            },
          ],
        },
        _ => null,
      };
      return body == null
          ? http.Response('', 404)
          : http.Response(jsonEncode(body), 200);
    });
  });

  tearDown(() {
    EventsService.instance.stop();
    EventsService.connectChannel = connectLocalTrustWsDefault;
    AppSettings.instance.clearApps();
    AppSettings.instance.clearLandingApp();
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  for (final (name, size) in [
    // Tall, so the whole list is built and its order can be read.
    ('narrow', const Size(360, 4000)),
    ('wide', const Size(1280, 4000)),
  ]) {
    testWidgets('lists requests, people, groups, then decisions ($name)', (
      tester,
    ) async {
      setViewport(tester, size);

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: const Scaffold(body: PeopleTab()),
        ),
      );
      await tester.pumpAndSettle();

      double top(Finder finder) => tester.getTopLeft(finder).dy;
      final headings = [
        for (final title in ['Requests', 'People', 'Groups']) find.text(title),
        find.text('Recent decisions'),
      ];
      final rows = [
        find.byKey(const ValueKey('user_row_ada')),
        find.byKey(const ValueKey('group_row_1')),
        find.byKey(const ValueKey('group_row_2')),
        find.byKey(const ValueKey('decision_row_0')),
      ];
      for (final finder in [...headings, ...rows]) {
        expect(finder, findsOneWidget);
      }
      for (var i = 1; i < headings.length; i++) {
        expect(top(headings[i]), greaterThan(top(headings[i - 1])));
      }
      expect(top(rows[0]), greaterThan(top(headings[1])));
      expect(top(rows[1]), greaterThan(top(headings[2])));
      expect(find.text('Every account'), findsOneWidget);
      expect(find.text('1 member'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Disposing the tab stops its refresh timer.
      await tester.pumpWidget(const SizedBox());
    });
  }

  // #2730: who was let in or turned away, by whom and when.
  // #5448: the audit log, as sentences, under everything else.
  testWidgets('lists the activity log under the recent decisions', (
    tester,
  ) async {
    setViewport(tester, const Size(1280, 4000));

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: const Scaffold(body: PeopleTab()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Activity log'), findsOneWidget);
    expect(find.byKey(const ValueKey('activity_row_4')), findsOneWidget);
    expect(find.text("ada denied eli's account request."), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Activity log')).dy,
      greaterThan(tester.getTopLeft(find.text('Recent decisions')).dy),
    );
  });

  testWidgets('lists the recent decisions under the accounts', (tester) async {
    setViewport(tester, const Size(1280, 2400));

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: const Scaffold(body: PeopleTab()),
      ),
    );
    await tester.pumpAndSettle();

    final row = find.byKey(const ValueKey('decision_row_0'));
    await tester.ensureVisible(row);
    expect(find.text('Recent decisions'), findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.text('eli')),
      findsOneWidget,
    );
    expect(find.text('Denied by ada · just now'), findsOneWidget);
    expect(
      tester.getTopLeft(row).dy,
      greaterThan(
        tester.getTopLeft(find.byKey(const ValueKey('user_row_ada'))).dy,
      ),
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  // #2482: an approved or denied request leaves the list, so the page says
  // what happened to it. #2730: and the decision joins the recent ones
  // without waiting for the Quark's event.
  for (final (action, said, outcome, recorded) in [
    (
      'approve',
      'Approved grace. They can sign in now.',
      'approved',
      'Approved by ada · just now',
    ),
    ('deny', "Denied grace's request.", 'denied', 'Denied by ada · just now'),
  ]) {
    testWidgets('says what $action did to the request', (tester) async {
      var decided = false;
      sharedHttpClientFactory = () => MockClient((request) async {
        final path = request.url.path;
        if (path == '$apiBasePath/admin/$action/grace') {
          decided = true;
          return http.Response('{}', 200);
        }
        final Object? body = switch (path) {
          '$apiBasePath/admin/users' => [
            {'id': 1, 'username': 'ada', 'isAdmin': true, 'status': 'active'},
            if (!decided)
              {
                'id': 2,
                'username': 'grace',
                'isAdmin': false,
                'status': 'pending',
              },
          ],
          '$apiBasePath/auth/status' => {
            'setup': true,
            'accessRequestsEnabled': true,
          },
          '$apiBasePath/admin/groups' => <Object>[],
          '$apiBasePath/admin/account-requests/history' => [
            if (decided)
              {
                'username': 'grace',
                'outcome': outcome,
                'decidedBy': 'ada',
                'decidedAt': DateTime.now().toUtc().toIso8601String(),
              },
          ],
          _ => null,
        };
        return body == null
            ? http.Response('', 404)
            : http.Response(jsonEncode(body), 200);
      });
      setViewport(tester, const Size(1280, 2400));

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: const Scaffold(body: PeopleTab()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No decisions yet'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('request_${action}_grace')));
      await tester.pumpAndSettle();
      if (action == 'approve') {
        await tester.tap(find.byKey(const ValueKey('account_apps_submit')));
        await tester.pumpAndSettle();
      }

      expect(decided, isTrue);
      expect(find.byKey(const ValueKey('request_row_grace')), findsNothing);
      expect(find.text(said), findsOneWidget);
      expect(find.text('No decisions yet'), findsNothing);
      expect(find.text(recorded), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });
  }

  // #2606, #2603, #2605: the tab survives 200% text on a phone and a
  // desktop, and every control on it, top to bottom, is labeled and big
  // enough to hit.
  testLargeText('the tab lays out', (tester, _) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: const Scaffold(body: PeopleTab()),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('group_row_2')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'add user lists every app on by default, sends apps, and keeps dialog open on 400 (#4118)',
    (tester) async {
      final createBodies = <Map<String, dynamic>>[];
      var returnBadRequest = true;
      final users = <Map<String, dynamic>>[
        {'id': 1, 'username': 'ada', 'isAdmin': true, 'status': 'active'},
      ];
      sharedHttpClientFactory = () => AuthSaltClient(
        MockClient((request) async {
          final path = request.url.path;
          if (path == '$apiBasePath/admin/users' && request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            createBodies.add(body);
            if (returnBadRequest) {
              return http.Response(
                jsonEncode({'error': 'unknown app id'}),
                400,
              );
            }
            users.add({
              'id': 2,
              'username': body['username'],
              'isAdmin': false,
              'status': 'active',
              'apps': body['apps'],
              'appsCustomized': body['apps'] != null,
            });
            return http.Response(jsonEncode(users.last), 201);
          }
          final Object? body = switch (path) {
            '$apiBasePath/admin/users' => users,
            '$apiBasePath/auth/status' => {
              'setup': true,
              'accessRequestsEnabled': true,
            },
            '$apiBasePath/admin/groups' => <Object>[],
            '$apiBasePath/admin/account-requests/history' => <Object>[],
            _ => null,
          };
          return body == null
              ? http.Response('', 404)
              : http.Response(jsonEncode(body), 200);
        }),
      );

      setViewport(tester, const Size(1280, 2400));
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: const Scaffold(body: PeopleTab()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('users_add')));
      await tester.pumpAndSettle();

      expect(find.text(AccountAppsPicker.explanation), findsOneWidget);
      for (final app in GrantableApp.values) {
        expect(
          tester
              .widget<SwitchListTile>(
                find.byKey(ValueKey('create_user_app_${app.id}')),
              )
              .value,
          isTrue,
        );
      }

      await tester.enterText(
        find.byKey(const ValueKey('create_user_username')),
        'dee',
      );
      await tester.enterText(
        find.byKey(const ValueKey('create_user_password')),
        'correct horse',
      );
      await tester.enterText(
        find.byKey(const ValueKey('create_user_confirm')),
        'correct horse',
      );
      // Keep only Chat on.
      for (final app in GrantableApp.values) {
        if (app == GrantableApp.chat) continue;
        final tile = find.byKey(ValueKey('create_user_app_${app.id}'));
        await tester.ensureVisible(tile);
        await tester.tap(tile);
        await tester.pump();
      }

      await tester.ensureVisible(
        find.byKey(const ValueKey('create_user_submit')),
      );
      await tester.tap(find.byKey(const ValueKey('create_user_submit')));
      await pumpWhileDeriving(tester);
      await tester.pumpAndSettle();

      // 400 keeps the dialog open and shows Errors.message copy.
      expect(find.byType(CreateUserDialog), findsOneWidget);
      expect(find.text('Unknown app id.'), findsOneWidget);
      expect(createBodies.single['apps'], ['chat']);

      // Turn Chat off too (all 9 off) and succeed.
      returnBadRequest = false;
      final chatTile = find.byKey(const ValueKey('create_user_app_chat'));
      await tester.ensureVisible(chatTile);
      await tester.tap(chatTile);
      await tester.pump();

      await tester.ensureVisible(
        find.byKey(const ValueKey('create_user_submit')),
      );
      await tester.tap(find.byKey(const ValueKey('create_user_submit')));
      await pumpWhileDeriving(tester);
      await tester.pumpAndSettle();

      expect(find.byType(CreateUserDialog), findsNothing);
      expect(createBodies.last['apps'], isEmpty);
      expect(find.byKey(const ValueKey('user_row_dee')), findsOneWidget);
      expect(find.text('Own apps: none'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'approve request asks for apps, cancel leaves pending, 400 stays open, confirm sends apps (#4118)',
    (tester) async {
      final approveBodies = <Map<String, dynamic>>[];
      var returnBadRequest = true;
      var approved = false;
      sharedHttpClientFactory = () => MockClient((request) async {
        final path = request.url.path;
        if (path == '$apiBasePath/admin/approve/grace' &&
            request.method == 'PUT') {
          approveBodies.add(jsonDecode(request.body) as Map<String, dynamic>);
          if (returnBadRequest) {
            return http.Response(jsonEncode({'error': 'unknown app id'}), 400);
          }
          approved = true;
          return http.Response('{}', 200);
        }
        final Object? body = switch (path) {
          '$apiBasePath/admin/users' => [
            {'id': 1, 'username': 'ada', 'isAdmin': true, 'status': 'active'},
            if (!approved)
              {
                'id': 2,
                'username': 'grace',
                'isAdmin': false,
                'status': 'pending',
              }
            else
              {
                'id': 2,
                'username': 'grace',
                'isAdmin': false,
                'status': 'active',
                'apps': approveBodies.last['apps'],
                'appsCustomized': approveBodies.last['apps'] != null,
              },
          ],
          '$apiBasePath/auth/status' => {
            'setup': true,
            'accessRequestsEnabled': true,
          },
          '$apiBasePath/admin/groups' => <Object>[],
          '$apiBasePath/admin/account-requests/history' => [
            if (approved)
              {
                'username': 'grace',
                'outcome': 'approved',
                'decidedBy': 'ada',
                'decidedAt': DateTime.now().toUtc().toIso8601String(),
              },
          ],
          _ => null,
        };
        return body == null
            ? http.Response('', 404)
            : http.Response(jsonEncode(body), 200);
      });

      setViewport(tester, const Size(1280, 2400));
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: const Scaffold(body: PeopleTab()),
        ),
      );
      await tester.pumpAndSettle();

      // Cancel leaves request pending and sends nothing.
      await tester.tap(find.byKey(const ValueKey('request_approve_grace')));
      await tester.pumpAndSettle();
      expect(find.byType(AccountAppsDialog), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('account_apps_cancel')));
      await tester.pumpAndSettle();
      expect(approveBodies, isEmpty);
      expect(find.byKey(const ValueKey('request_row_grace')), findsOneWidget);

      // Re-open, toggle off everything except Photos and Chat, hit 400 first.
      await tester.tap(find.byKey(const ValueKey('request_approve_grace')));
      await tester.pumpAndSettle();
      for (final app in GrantableApp.values) {
        if (app == GrantableApp.photos || app == GrantableApp.chat) continue;
        final tile = find.byKey(ValueKey('account_apps_${app.id}'));
        await tester.ensureVisible(tile);
        await tester.tap(tile);
        await tester.pump();
      }

      await tester.tap(find.byKey(const ValueKey('account_apps_submit')));
      await tester.pumpAndSettle();
      expect(find.byType(AccountAppsDialog), findsOneWidget);
      expect(find.text('Unknown app id.'), findsOneWidget);
      expect(find.byKey(const ValueKey('request_row_grace')), findsOneWidget);

      // Retry and confirm.
      returnBadRequest = false;
      await tester.tap(find.byKey(const ValueKey('account_apps_submit')));
      await tester.pumpAndSettle();

      expect(find.byType(AccountAppsDialog), findsNothing);
      expect(approveBodies.last['apps'], ['photos', 'chat']);
      expect(find.byKey(const ValueKey('request_row_grace')), findsNothing);
      expect(find.byKey(const ValueKey('user_row_grace')), findsOneWidget);
      expect(find.text('Own apps: Photos, Chat'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'saving a following account with the default apps keeps it following (#5132)',
    (tester) async {
      EventsService.connectChannel = (uri, {headers}) => FakeChannel();
      mockSecureStorage();
      SharedPreferences.setMockInitialValues({});
      final settings = AppSettings.instance;
      await settings.load();
      await settings.addHost(
        HostEntry(name: 'Quark', hostAddress: 'https://quark.local'),
      );
      await settings.setSessionToken('a-token');
      await settings.setUsername('ada');
      addTearDown(() async {
        EventsService.instance.stop();
        EventsService.connectChannel = connectLocalTrustWsDefault;
        settings.isAdmin.value = false;
        settings.clearApps();
        while (settings.hosts.isNotEmpty) {
          await settings.removeHost(settings.hosts.length - 1);
        }
      });

      const defaults = ['files', 'chat'];
      final putBodies = <Map<String, Object?>>[];
      sharedHttpClientFactory = () => MockClient((request) async {
        final path = request.url.path;
        if (path == '$apiBasePath/admin/users/bob/apps' &&
            request.method == 'PUT') {
          final body = (jsonDecode(request.body) as Map)
              .cast<String, Object?>();
          putBodies.add(body);
          return http.Response(
            jsonEncode({
              'apps': body['apps'] ?? defaults,
              'appsCustomized': body.containsKey('apps'),
              'landingApp': body['landingApp'],
            }),
            200,
          );
        }
        final Object? body = switch (path) {
          '$apiBasePath/admin/users' => [
            {
              'id': 1,
              'username': 'ada',
              'isAdmin': true,
              'status': 'active',
              'apps': defaults,
            },
            {
              'id': 2,
              'username': 'bob',
              'isAdmin': false,
              'status': 'active',
              'apps': defaults,
            },
          ],
          '$apiBasePath/admin/apps/default' => {'apps': defaults},
          '$apiBasePath/auth/status' => {
            'setup': true,
            'accessRequestsEnabled': true,
          },
          '$apiBasePath/admin/groups' => <Object>[],
          '$apiBasePath/admin/account-requests/history' => <Object>[],
          _ => null,
        };
        return body == null
            ? http.Response('', 404)
            : http.Response(jsonEncode(body), 200);
      });

      setViewport(tester, const Size(1280, 2400));
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: const Scaffold(body: PeopleTab()),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> openBobsApps() async {
        await tester.tap(find.byKey(const ValueKey('user_menu_bob')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('user_action_apps_bob')));
        await tester.pumpAndSettle();
      }

      // Saved unchanged: nothing is sent.
      await openBobsApps();
      await tester.tap(find.byKey(const ValueKey('account_apps_submit')));
      await tester.pumpAndSettle();
      expect(find.byType(AccountAppsDialog), findsNothing);
      expect(putBodies, isEmpty);

      // Only the opening app changed: it is sent without the apps.
      await openBobsApps();
      final landing = find.byKey(const ValueKey('account_apps_landing_app'));
      await tester.ensureVisible(landing);
      await tester.tap(landing);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chat').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('account_apps_submit')));
      await tester.pumpAndSettle();
      expect(find.byType(AccountAppsDialog), findsNothing);
      expect(putBodies, [
        {'landingApp': 'chat'},
      ]);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'account rows show restricted apps only, edit apps works on others and self, and live-updates on account_changed (#4118)',
    (tester) async {
      final channels = <FakeChannel>[];
      EventsService.connectChannel = (uri, {headers}) {
        final channel = FakeChannel();
        channels.add(channel);
        return channel;
      };
      mockSecureStorage();
      SharedPreferences.setMockInitialValues({});
      final settings = AppSettings.instance;
      await settings.load();
      await settings.addHost(
        HostEntry(name: 'Quark', hostAddress: 'https://quark.local'),
      );
      await settings.setSessionToken('a-token');
      await settings.setUsername('ada');
      addTearDown(() async {
        EventsService.instance.stop();
        EventsService.connectChannel = connectLocalTrustWsDefault;
        settings.isAdmin.value = false;
        settings.clearApps();
        while (settings.hosts.isNotEmpty) {
          await settings.removeHost(settings.hosts.length - 1);
        }
      });

      final appsByUser = <String, List<String>>{
        'ada': List.of(GrantableApp.allIds),
        'bob': ['photos', 'chat'],
      };
      final putRequests = <(String, List<String>)>[];
      var returnBadRequest = true;

      sharedHttpClientFactory = () => MockClient((request) async {
        final path = request.url.path;
        if (path.startsWith('$apiBasePath/admin/users/') &&
            path.endsWith('/apps') &&
            request.method == 'PUT') {
          final target = path.split('/')[5];
          final apps = ((jsonDecode(request.body) as Map)['apps'] as List)
              .cast<String>();
          putRequests.add((target, apps));
          if (returnBadRequest) {
            return http.Response(jsonEncode({'error': 'unknown app id'}), 400);
          }
          appsByUser[target] = apps;
          return http.Response(jsonEncode({'apps': apps}), 200);
        }
        final Object? body = switch (path) {
          '$apiBasePath/admin/users' => [
            {
              'id': 1,
              'username': 'ada',
              'isAdmin': true,
              'status': 'active',
              'apps': appsByUser['ada'],
              'appsCustomized':
                  appsByUser['ada']!.length < GrantableApp.values.length,
            },
            {
              'id': 2,
              'username': 'bob',
              'isAdmin': false,
              'status': 'active',
              'apps': appsByUser['bob'],
              'appsCustomized':
                  appsByUser['bob']!.length < GrantableApp.values.length,
            },
          ],
          '$apiBasePath/auth/status' => {
            'setup': true,
            'accessRequestsEnabled': true,
          },
          '$apiBasePath/admin/groups' => <Object>[],
          '$apiBasePath/admin/account-requests/history' => <Object>[],
          _ => null,
        };
        return body == null
            ? http.Response('', 404)
            : http.Response(jsonEncode(body), 200);
      });

      setViewport(tester, const Size(1280, 2400));
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: const Scaffold(body: PeopleTab()),
        ),
      );
      await tester.pumpAndSettle();

      // ada follows the default apps; bob has his own, Photos and Chat.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('user_row_ada')),
          matching: find.textContaining('Own apps:'),
        ),
        findsNothing,
      );
      expect(find.text('Own apps: Photos, Chat'), findsOneWidget);

      // Edit bob's apps; verify 400 stays open, then succeed.
      await tester.tap(find.byKey(const ValueKey('user_menu_bob')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('user_action_promote_bob')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('user_action_apps_bob')));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('account_apps_photos')),
            )
            .value,
        isTrue,
      );
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('account_apps_files')),
            )
            .value,
        isFalse,
      );

      final vaultTile = find.byKey(const ValueKey('account_apps_vault'));
      await tester.ensureVisible(vaultTile);
      await tester.tap(vaultTile);
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('account_apps_submit')));
      await tester.pumpAndSettle();
      expect(find.byType(AccountAppsDialog), findsOneWidget);
      expect(find.text('Unknown app id.'), findsOneWidget);

      returnBadRequest = false;
      await tester.tap(find.byKey(const ValueKey('account_apps_submit')));
      await tester.pumpAndSettle();
      expect(find.byType(AccountAppsDialog), findsNothing);
      expect(putRequests.last.$1, 'bob');
      expect(putRequests.last.$2, ['photos', 'chat', 'vault']);
      expect(find.text('Own apps: Photos, Chat, Vault'), findsOneWidget);

      // Signed-in admin (ada) can edit own apps and has no other admin actions.
      await tester.tap(find.byKey(const ValueKey('user_menu_ada')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('user_action_apps_ada')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('user_action_demote_ada')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('user_action_apps_ada')));
      await tester.pumpAndSettle();

      final filesTile = find.byKey(const ValueKey('account_apps_files'));
      await tester.ensureVisible(filesTile);
      await tester.tap(filesTile);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('account_apps_submit')));
      await tester.pumpAndSettle();

      expect(putRequests.last.$1, 'ada');
      expect(putRequests.last.$2, isNot(contains('files')));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('user_row_ada')),
          matching: find.textContaining('Own apps:'),
        ),
        findsOneWidget,
      );

      // Live update when another admin changes bob's apps via account_changed.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1100)),
      );
      appsByUser['bob'] = ['chat'];
      channels.last.send('{"kind":"account_changed","path":""}');
      await tester.pumpAndSettle();

      expect(find.text('Own apps: Chat'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Message action hides without chat grant and reacts live (#4119)',
    (tester) async {
      AppSettings.instance.setApps([AppId.files]);
      sharedHttpClientFactory = () => MockClient((request) async {
        final Object? body = switch (request.url.path) {
          '$apiBasePath/admin/users' => [
            {'id': 1, 'username': 'ada', 'isAdmin': true, 'status': 'active'},
            {'id': 2, 'username': 'bob', 'isAdmin': false, 'status': 'active'},
          ],
          '$apiBasePath/auth/status' => {
            'setup': true,
            'accessRequestsEnabled': true,
          },
          '$apiBasePath/admin/groups' => <Object>[],
          '$apiBasePath/admin/account-requests/history' => <Object>[],
          _ => null,
        };
        return body == null
            ? http.Response('', 404)
            : http.Response(jsonEncode(body), 200);
      });
      setViewport(tester, const Size(1280, 2400));

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: const Scaffold(body: PeopleTab()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('user_menu_bob')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('user_action_message_bob')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('user_action_promote_bob')),
        findsOneWidget,
      );

      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      AppSettings.instance.setApps([AppId.files, AppId.chat]);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('user_menu_bob')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('user_action_message_bob')),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'create, approve, and edit apps preserve untouched landingApp and send explicit changes (#4120)',
    (tester) async {
      final createdBodies = <Map<String, dynamic>>[];
      final approveBodies = <Map<String, dynamic>>[];
      final appsBodies = <(String, Map<String, dynamic>)>[];
      final users = <Map<String, dynamic>>[
        {
          'id': 1,
          'username': 'ada',
          'isAdmin': true,
          'status': 'active',
          'apps': List.of(GrantableApp.allIds),
          'landingApp': null,
        },
        {
          'id': 2,
          'username': 'bob',
          'isAdmin': false,
          'status': 'active',
          'apps': ['files', 'photos', 'chat'],
          'landingApp': 'chat',
        },
        {
          'id': 3,
          'username': 'grace',
          'isAdmin': false,
          'status': 'pending',
          'apps': List.of(GrantableApp.allIds),
          'landingApp': null,
        },
      ];
      var gracePending = true;

      sharedHttpClientFactory = () => AuthSaltClient(
        MockClient((request) async {
          final path = request.url.path;
          if (path == '$apiBasePath/admin/users' && request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            createdBodies.add(body);
            final added = {
              'id': 4,
              'username': body['username'],
              'isAdmin': false,
              'status': 'active',
              'apps': body['apps'],
              'landingApp': body['landingApp'],
            };
            users.add(added);
            return http.Response(jsonEncode(added), 201);
          }
          if (path == '$apiBasePath/admin/approve/grace' &&
              request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            approveBodies.add(body);
            gracePending = false;
            final grace = users.firstWhere((u) => u['username'] == 'grace');
            grace['status'] = 'active';
            grace['apps'] = body['apps'];
            grace['landingApp'] = body['landingApp'];
            return http.Response('{}', 200);
          }
          if (path == '$apiBasePath/admin/users/bob/apps' &&
              request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            appsBodies.add(('bob', body));
            final bob = users.firstWhere((u) => u['username'] == 'bob');
            bob['apps'] = body['apps'];
            if (body.containsKey('landingApp')) {
              bob['landingApp'] = body['landingApp'];
            }
            return http.Response(
              jsonEncode({
                'apps': bob['apps'],
                'landingApp': bob['landingApp'],
              }),
              200,
            );
          }
          final Object? body = switch (path) {
            '$apiBasePath/admin/users' => [
              for (final u in users)
                if (u['username'] != 'grace' ||
                    gracePending ||
                    u['status'] == 'active')
                  u,
            ],
            '$apiBasePath/auth/status' => {
              'setup': true,
              'accessRequestsEnabled': true,
            },
            '$apiBasePath/admin/groups' => <Object>[],
            '$apiBasePath/admin/account-requests/history' => <Object>[],
            _ => null,
          };
          return body == null
              ? http.Response('', 404)
              : http.Response(jsonEncode(body), 200);
        }),
      );

      setViewport(tester, const Size(1280, 2400));
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: const Scaffold(body: PeopleTab()),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Add user picking Chat as landing app.
      await tester.tap(find.byKey(const ValueKey('users_add')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('create_user_username')),
        'dee',
      );
      await tester.enterText(
        find.byKey(const ValueKey('create_user_password')),
        'correct horse',
      );
      await tester.enterText(
        find.byKey(const ValueKey('create_user_confirm')),
        'correct horse',
      );
      final createLanding = find.byKey(
        const ValueKey('create_user_landing_app'),
      );
      await tester.ensureVisible(createLanding);
      await tester.tap(createLanding);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chat').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('create_user_submit')),
      );
      await tester.tap(find.byKey(const ValueKey('create_user_submit')));
      await pumpWhileDeriving(tester);
      await tester.pumpAndSettle();
      expect(createdBodies.single['landingApp'], 'chat');

      // 2. Approve grace picking Photos as landing app.
      await tester.tap(find.byKey(const ValueKey('request_approve_grace')));
      await tester.pumpAndSettle();
      final approveLanding = find.byKey(
        const ValueKey('account_apps_landing_app'),
      );
      await tester.ensureVisible(approveLanding);
      await tester.tap(approveLanding);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Photos').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('account_apps_submit')));
      await tester.pumpAndSettle();
      expect(approveBodies.single['landingApp'], 'photos');

      // 3. Edit bob (landingApp: 'chat'): toggle Chat off WITHOUT touching the
      // Opens on dropdown -> submits without 'landingApp' key (preserving it!).
      await tester.tap(find.byKey(const ValueKey('user_menu_bob')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('user_action_apps_bob')));
      await tester.pumpAndSettle();
      final chatTile = find.byKey(const ValueKey('account_apps_chat'));
      await tester.ensureVisible(chatTile);
      await tester.tap(chatTile);
      await tester.pumpAndSettle();
      expect(
        find.text('Saved choice (Chat) stays if re-enabled.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('account_apps_submit')));
      await tester.pumpAndSettle();

      expect(appsBodies.last.$2.containsKey('landingApp'), isFalse);

      // Re-open bob, re-enable Chat -> saved choice restores; explicitly pick
      // Automatic -> submits landingApp: null.
      await tester.tap(find.byKey(const ValueKey('user_menu_bob')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('user_action_apps_bob')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(chatTile);
      await tester.tap(chatTile);
      await tester.pumpAndSettle();
      await tester.ensureVisible(approveLanding);
      await tester.tap(approveLanding);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Automatic').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('account_apps_submit')));
      await tester.pumpAndSettle();

      expect(appsBodies.last.$2['landingApp'], isNull);

      await tester.pumpWidget(const SizedBox());
    },
  );

  // #5132: the Quark-wide default apps, accounts that follow them, and
  // putting a customized account back on them.
  testWidgets(
    'changes the default apps, resets a customized account, and adds one '
    'that follows the default',
    (tester) async {
      var defaults = <String>['files', 'chat'];
      final requests = <String>[];
      final createBodies = <Map<String, dynamic>>[];
      final users = <Map<String, dynamic>>[
        {
          'id': 1,
          'username': 'ada',
          'isAdmin': true,
          'status': 'active',
          'apps': defaults,
        },
        {
          'id': 2,
          'username': 'bob',
          'isAdmin': false,
          'status': 'active',
          'apps': ['photos'],
          'appsCustomized': true,
        },
      ];
      sharedHttpClientFactory = () => AuthSaltClient(
        MockClient((request) async {
          final path = request.url.path;
          final key = '${request.method} $path';
          if (key == 'PUT $apiBasePath/admin/apps/default') {
            requests.add(key);
            defaults = ((jsonDecode(request.body) as Map)['apps'] as List)
                .cast<String>();
            for (final u in users) {
              if (u['appsCustomized'] != true) u['apps'] = defaults;
            }
            return http.Response(jsonEncode({'apps': defaults}), 200);
          }
          if (key == 'DELETE $apiBasePath/admin/users/bob/apps') {
            requests.add(key);
            users[1]
              ..['apps'] = defaults
              ..['appsCustomized'] = false;
            return http.Response(jsonEncode(users[1]), 200);
          }
          if (key == 'POST $apiBasePath/admin/users') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            createBodies.add(body);
            users.add({
              'id': 3,
              'username': body['username'],
              'status': 'active',
              'apps': body['apps'] ?? defaults,
              'appsCustomized': body['apps'] != null,
            });
            return http.Response(jsonEncode(users.last), 201);
          }
          final Object? body = switch (path) {
            '$apiBasePath/admin/users' => users,
            '$apiBasePath/admin/apps/default' => {'apps': defaults},
            '$apiBasePath/auth/status' => {
              'setup': true,
              'accessRequestsEnabled': true,
            },
            '$apiBasePath/admin/groups' => <Object>[],
            '$apiBasePath/admin/account-requests/history' => <Object>[],
            _ => null,
          };
          return body == null
              ? http.Response('', 404)
              : http.Response(jsonEncode(body), 200);
        }),
      );

      setViewport(tester, const Size(1280, 2400));
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: const Scaffold(body: PeopleTab()),
        ),
      );
      await tester.pumpAndSettle();

      final tile = find.byKey(const ValueKey('default_apps_tile'));
      expect(
        find.descendant(
          of: tile,
          matching: find.textContaining('Files, Chat', findRichText: true),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('user_row_ada')),
          matching: find.text('Default apps'),
        ),
        findsOneWidget,
      );
      expect(find.text('Own apps: Photos'), findsOneWidget);

      // The default picker is the account picker without an opening app.
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.byType(AccountAppsDialog), findsOneWidget);
      expect(
        find.byKey(const ValueKey('default_apps_landing_app')),
        findsNothing,
      );
      final vault = find.byKey(const ValueKey('default_apps_vault'));
      await tester.ensureVisible(vault);
      await tester.tap(vault);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('default_apps_submit')));
      await tester.pumpAndSettle();

      expect(find.byType(AccountAppsDialog), findsNothing);
      expect(requests, ['PUT $apiBasePath/admin/apps/default']);
      expect(defaults, ['files', 'chat', 'vault']);
      expect(
        find.descendant(
          of: tile,
          matching: find.textContaining(
            'Files, Chat, Vault',
            findRichText: true,
          ),
        ),
        findsOneWidget,
      );

      // A following account offers no reset; a customized one does.
      await tester.tap(find.byKey(const ValueKey('user_menu_ada')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('user_action_reset_apps_ada')),
        findsNothing,
      );
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('user_menu_bob')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('user_action_reset_apps_bob')),
      );
      await tester.pumpAndSettle();

      expect(requests.last, 'DELETE $apiBasePath/admin/users/bob/apps');
      expect(find.text('bob uses the default apps now.'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('user_row_bob')),
          matching: find.text('Default apps'),
        ),
        findsOneWidget,
      );

      // Adding an account starts from the default and, left as is, follows it.
      await tester.tap(find.byKey(const ValueKey('users_add')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('create_user_app_photos')),
            )
            .value,
        isFalse,
      );
      await tester.enterText(
        find.byKey(const ValueKey('create_user_username')),
        'dee',
      );
      await tester.enterText(
        find.byKey(const ValueKey('create_user_password')),
        'correct horse',
      );
      await tester.enterText(
        find.byKey(const ValueKey('create_user_confirm')),
        'correct horse',
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('create_user_submit')),
      );
      await tester.tap(find.byKey(const ValueKey('create_user_submit')));
      await pumpWhileDeriving(tester);
      await tester.pumpAndSettle();

      expect(createBodies.single.containsKey('apps'), isFalse);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('user_row_dee')),
          matching: find.text('Default apps'),
        ),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox());
    },
  );

  // #5223: Make admin says what it gives and changes nothing until confirmed.
  testWidgets('Make admin asks first, and canceling changes nothing', (
    tester,
  ) async {
    final promoted = <String>[];
    sharedHttpClientFactory = () => MockClient((request) async {
      if (request.method == 'PUT' &&
          request.url.path.startsWith('$apiBasePath/admin/promote/')) {
        promoted.add(request.url.pathSegments.last);
        return http.Response('{}', 200);
      }
      final Object? body = switch (request.url.path) {
        '$apiBasePath/admin/users' => [
          {'id': 1, 'username': 'ada', 'isAdmin': true, 'status': 'active'},
          {'id': 2, 'username': 'bob', 'isAdmin': false, 'status': 'active'},
        ],
        '$apiBasePath/auth/status' => {
          'setup': true,
          'accessRequestsEnabled': true,
        },
        '$apiBasePath/admin/groups' => <Object>[],
        '$apiBasePath/admin/account-requests/history' => <Object>[],
        _ => null,
      };
      return body == null
          ? http.Response('', 404)
          : http.Response(jsonEncode(body), 200);
    });
    setViewport(tester, const Size(1280, 2400));
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: const Scaffold(body: PeopleTab()),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> chooseMakeAdmin() async {
      await tester.tap(find.byKey(const ValueKey('user_menu_bob')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('user_action_promote_bob')));
      await tester.pumpAndSettle();
    }

    await chooseMakeAdmin();
    expect(find.text('Make bob an admin?'), findsOneWidget);
    expect(
      find.text(
        "They can open everyone's files and photos, including photos marked "
        'private, remove accounts, including yours, and reset this Quark. '
        "They can't open your vault or your private chats.",
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('promote_user_cancel')));
    await tester.pumpAndSettle();
    expect(find.text('Make bob an admin?'), findsNothing);
    expect(promoted, isEmpty);

    await chooseMakeAdmin();
    await tester.tap(find.byKey(const ValueKey('promote_user_confirm')));
    await tester.pumpAndSettle();
    expect(promoted, ['bob']);

    await tester.pumpWidget(const SizedBox());
  });

  // #5224: Print household sheet opens from Settings > People with the
  // Quark's connect details and one-admin notice when there is one admin.
  testWidgets(
    'Print household sheet opens dialog from People section (#5224)',
    (tester) async {
      sharedHttpClientFactory = () => MockClient((request) async {
        final Object? body = switch (request.url.path) {
          '$apiBasePath/admin/users' => [
            {'id': 1, 'username': 'ada', 'isAdmin': true, 'status': 'active'},
            {'id': 2, 'username': 'bob', 'isAdmin': false, 'status': 'active'},
          ],
          '$apiBasePath/auth/status' => {
            'setup': true,
            'accessRequestsEnabled': true,
          },
          '$apiBasePath/admin/groups' => <Object>[],
          '$apiBasePath/admin/account-requests/history' => <Object>[],
          '$apiBasePath/identity/connect' => {
            'homeAddress': 'https://miller.local',
            'fingerprint': 'ABCD-EFGH-IJKL-MNOP',
            'pairingLink':
                'https://miller.local/connect?id=ABCD-EFGH-IJKL-MNOP',
          },
          '$apiBasePath/hostname' => {
            'available': true,
            'hostname': 'miller',
            'advertisedHostname': 'miller',
          },
          _ => null,
        };
        return body == null
            ? http.Response('', 404)
            : http.Response(jsonEncode(body), 200);
      });
      setViewport(tester, const Size(1280, 2400));
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: const Scaffold(body: PeopleTab()),
        ),
      );
      await tester.pumpAndSettle();

      final tile = find.byKey(const ValueKey('household_sheet_tile'));
      expect(tile, findsOneWidget);
      await tester.tap(tile);
      await tester.pumpAndSettle();

      expect(find.byType(HouseholdSheetDialogHost), findsOneWidget);
      expect(
        find.byKey(const ValueKey('household_sheet_one_admin_notice')),
        findsOneWidget,
      );
      expect(find.textContaining('https://miller.local'), findsOneWidget);
      expect(find.textContaining('ABCD-EFGH-IJKL-MNOP'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('household_sheet_name_second_adult')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HouseholdSheetDialogHost), findsNothing);

      await tester.pumpWidget(const SizedBox());
    },
  );
}
