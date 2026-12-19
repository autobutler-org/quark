import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/users_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/user_account.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Users page's state: the accounts, promote and demote (#1662), and
/// requests with the access-requests setting (#1908).
void main() {
  const ada = UserAccount(id: 1, username: 'ada', isAdmin: true);
  const bob = UserAccount(id: 2, username: 'bob');
  const cy = UserAccount(id: 3, username: 'cy', status: UserAccount.pending);

  late List<UserAccount> users;
  late List<String> calls;
  late bool accessRequests;
  late List<String> defaultApps;

  setUp(() {
    users = [ada, bob, cy];
    calls = [];
    accessRequests = true;
    defaultApps = GrantableApp.allIds;
  });

  UsersController controller({
    Object? actionError,
    Object? listError,
    Object? setAccessError,
    Object? createError,
    Object? sharedScreensError,
    Object? defaultAppsError,
    Future<List<UserAccount>> Function()? listUsers,
    Future<void> Function(String)? promoteUser,
    Future<List<String>> Function(
      String,
      List<String>?, {
      bool updateLandingApp,
      String? landingApp,
    })?
    setUserApps,
  }) {
    Future<void> action(String name, String username) async {
      calls.add('$name $username');
      if (actionError != null) throw actionError;
    }

    return UsersController(
      selfUsername: 'ada',
      listUsers:
          listUsers ??
          () async {
            calls.add('list');
            if (listError != null) throw listError;
            return users;
          },
      promoteUser: promoteUser ?? (u) => action('promote', u),
      demoteUser: (u) => action('demote', u),
      approveRequest: (u, {apps, landingApp}) async {
        calls.add(
          'approve $u'
          '${apps == null ? '' : ' $apps'}'
          '${landingApp == null ? '' : ' landing=$landingApp'}',
        );
        if (actionError != null) throw actionError;
      },
      setUserApps:
          setUserApps ??
          (u, apps, {updateLandingApp = false, landingApp}) async {
            calls.add(
              'setApps $u $apps'
              '${updateLandingApp ? ' updateLanding=$landingApp' : ''}',
            );
            if (actionError != null) throw actionError;
            return apps ?? const [];
          },
      resetUserApps: (u) => action('resetApps', u),
      readDefaultApps: () async {
        if (defaultAppsError != null) throw defaultAppsError;
        return defaultApps;
      },
      setDefaultApps: (apps) async {
        calls.add('setDefaultApps $apps');
        if (actionError != null) throw actionError;
        defaultApps = apps;
        return apps;
      },
      denyRequest: (u) => action('deny', u),
      disableUser: (u) => action('disable', u),
      enableUser: (u) => action('enable', u),
      deleteUser: (u) async {
        await action('delete', u);
        return 2;
      },
      readAccessRequests: () async => accessRequests,
      setAccessRequests: (enabled) async {
        calls.add('access $enabled');
        if (setAccessError != null) throw setAccessError;
        return enabled;
      },
      readSharedScreens: () async {
        if (sharedScreensError != null) throw sharedScreensError;
        return false;
      },
      setSharedScreens: (enabled) async {
        calls.add('shared screens $enabled');
        return enabled;
      },
      createUser:
          ({required username, required password, apps, landingApp}) async {
            calls.add(
              'create $username'
              '${apps == null ? '' : ' $apps'}'
              '${landingApp == null ? '' : ' landing=$landingApp'}',
            );
            if (createError != null) throw createError;
            return UserAccount(
              id: 9,
              username: username,
              apps: apps ?? GrantableApp.allIds,
              landingApp: landingApp,
            );
          },
      openDirectMessage: (userIds, {fromChannelId}) async {
        calls.add('open dm ${userIds.join(',')}');
        if (actionError != null) throw actionError;
        return const ChatChannel(
          id: 12,
          name: '',
          kind: ChatChannel.directKind,
        );
      },
    );
  }

  // #2423: Message on an account opens the direct message with them.
  test('messages an account by its id', () async {
    final c = controller();
    await c.load();
    calls.clear();

    expect(await c.message('bob'), 12);
    expect(calls, ['open dm 2']);
  });

  test('a refused message throws for the page to word', () async {
    final c = controller(actionError: const ApiException(404));
    await c.load();

    await expectLater(c.message('bob'), throwsA(isA<ApiException>()));
  });

  test('loads the accounts and the requests apart', () async {
    final c = controller();
    var notified = 0;
    c.addListener(() => notified++);

    await c.load();

    expect(c.accounts, const [
      UserAccountItem(username: 'ada', isAdmin: true),
      UserAccountItem(username: 'bob'),
    ]);
    expect(c.pending, const [
      UserAccountItem(username: 'cy', status: UserAccountStatus.pending),
    ]);
    expect(c.accessRequestsEnabled, isTrue);
    expect(c.hasLoaded, isTrue);
    expect(c.error, isNull);
    // Once as the load starts, once when it lands.
    expect(notified, 2);
  });

  test('maps a disabled account to its status', () {
    expect(
      UsersController.itemFor(
        const UserAccount(id: 4, username: 'dee', status: UserAccount.disabled),
      ).status,
      UserAccountStatus.disabled,
    );
  });

  test('offers only accounts that can sign in as group members', () async {
    users = [
      ...users,
      const UserAccount(id: 4, username: 'dee', status: UserAccount.disabled),
    ];
    final c = controller();

    await c.load();

    // cy is pending and dee is turned off; the Quark refuses both (#1910).
    expect(c.activeAccounts, const [
      PrincipalItem(kind: PrincipalKind.user, id: 1, name: 'ada'),
      PrincipalItem(kind: PrincipalKind.user, id: 2, name: 'bob'),
    ]);
  });

  test('keeps the failure raw, and a good load clears it', () async {
    var fail = true;
    final c = controller(
      listUsers: () async {
        if (fail) throw const ApiException(500);
        return users;
      },
    );

    await c.load();
    expect(c.error, isA<ApiException>());
    expect(c.hasLoaded, isFalse);
    expect(c.accessRequestsEnabled, isNull);

    fail = false;
    await c.load();
    expect(c.error, isNull);
    expect(c.accounts, hasLength(2));
  });

  test('a slow load cannot overwrite a newer one', () async {
    final slow = Completer<List<UserAccount>>();
    var first = true;
    final c = controller(
      listUsers: () {
        if (first) {
          first = false;
          return slow.future;
        }
        return Future.value(const [bob]);
      },
    );

    final stale = c.load();
    await c.load();
    slow.complete(const [ada, bob]);
    await stale;

    expect(c.accounts, const [UserAccountItem(username: 'bob')]);
  });

  for (final (name, call, run) in [
    ('promotes', 'promote', (UsersController c) => c.promote('bob')),
    ('demotes', 'demote', (UsersController c) => c.demote('bob')),
    ('approves', 'approve', (UsersController c) => c.approve('bob')),
    ('denies', 'deny', (UsersController c) => c.deny('bob')),
    (
      'resets to the default apps',
      'resetApps',
      (UsersController c) => c.resetApps('bob'),
    ),
    ('turns off', 'disable', (UsersController c) => c.disable('bob')),
    ('turns on', 'enable', (UsersController c) => c.enable('bob')),
    ('deletes', 'delete', (UsersController c) => c.delete('bob')),
  ]) {
    test('$name, then reloads', () async {
      final c = controller();

      final error = await run(c);

      expect(error, isNull);
      expect(calls, ['$call bob', 'list']);
      expect(c.busyUsernames, isEmpty);
    });
  }

  test('hands back a refused action and does not reload', () async {
    const refusal = MessageException(Errors.lastAdmin);
    final c = controller(actionError: refusal);

    final error = await c.demote('ada');

    expect(error, same(refusal));
    expect(calls, ['demote ada']);
    expect(c.busyUsernames, isEmpty);
  });

  test('marks the account busy while its action is in flight', () async {
    final gate = Completer<void>();
    final c = controller(promoteUser: (_) => gate.future);

    final pending = c.promote('bob');
    expect(c.busyUsernames, {'bob'});

    // A second tap on the same account while the first is in flight is a
    // no-op, not a second request.
    expect(await c.promote('bob'), isNull);

    gate.complete();
    await pending;
    expect(c.busyUsernames, isEmpty);
  });

  test('creates the account, then reloads', () async {
    final c = controller();

    final created = await c.create(
      const CreateUserInput(username: 'dee', password: 'hunter2hunter2'),
    );

    expect(created, isTrue);
    expect(calls, ['create dee ${GrantableApp.allIds}', 'list']);
    expect(c.createError, isNull);
    expect(c.isCreating, isFalse);
  });

  test(
    'creates with restricted or empty apps and passes them through',
    () async {
      final c = controller();

      expect(
        await c.create(
          const CreateUserInput(
            username: 'chatter',
            password: 'hunter2hunter2',
            apps: {GrantableApp.chat},
          ),
        ),
        isTrue,
      );
      expect(
        await c.create(
          const CreateUserInput(
            username: 'none',
            password: 'hunter2hunter2',
            apps: {},
          ),
        ),
        isTrue,
      );
      expect(calls, [
        'create chatter [chat]',
        'list',
        'create none []',
        'list',
      ]);
    },
  );

  test(
    'keeps a refused create for the open dialog, reloading nothing',
    () async {
      const refusal = MessageException('that username is taken');
      final c = controller(createError: refusal);

      final created = await c.create(
        const CreateUserInput(username: 'bob', password: 'hunter2hunter2'),
      );

      expect(created, isFalse);
      expect(c.createError, same(refusal));
      expect(calls, ['create bob ${GrantableApp.allIds}']);

      c.clearCreateError();
      expect(c.createError, isNull);
    },
  );

  test('a second create while one is in flight sends nothing', () async {
    final gate = Completer<UserAccount>();
    var creates = 0;
    final c = UsersController(
      listUsers: () async => users,
      readAccessRequests: () async => true,
      createUser: ({required username, required password, apps, landingApp}) {
        creates++;
        return gate.future;
      },
    );
    const input = CreateUserInput(username: 'dee', password: 'hunter2hunter2');

    final first = c.create(input);
    expect(c.isCreating, isTrue);
    expect(await c.create(input), isFalse);
    gate.complete(const UserAccount(id: 9, username: 'dee'));
    await first;

    expect(creates, 1);
  });

  test('saves the access-requests setting the Quark returns', () async {
    final c = controller();
    await c.load();

    final error = await c.setAccessRequestsEnabled(false);

    expect(error, isNull);
    expect(c.accessRequestsEnabled, isFalse);
    expect(c.isSavingAccessRequests, isFalse);
    expect(calls.last, 'access false');
  });

  test('a refused setting change leaves the setting as it was', () async {
    final c = controller(setAccessError: const ApiException(500));
    await c.load();

    final error = await c.setAccessRequestsEnabled(false);

    expect(error, isA<ApiException>());
    expect(c.accessRequestsEnabled, isTrue);
    expect(c.isSavingAccessRequests, isFalse);
  });

  test('a response landing after dispose does not notify', () async {
    final slow = Completer<List<UserAccount>>();
    final c = controller(listUsers: () => slow.future);

    final loading = c.load();
    c.dispose();
    slow.complete(users);

    await expectLater(loading, completes);
  });

  // #3438: the shared frame setting starts off, saves, and a failure to read
  // it hides its switch without hiding the accounts.
  test('loads and saves the shared frame setting', () async {
    final c = controller();
    await c.load();
    expect(c.sharedScreensEnabled, isFalse);

    expect(await c.setSharedScreensEnabled(true), isNull);
    expect(calls, contains('shared screens true'));
    expect(c.sharedScreensEnabled, isTrue);
    expect(c.isSavingSharedScreens, isFalse);
  });

  test(
    'a shared frame setting it cannot read hides only that switch',
    () async {
      final c = controller(sharedScreensError: const ApiException(500, 'x'));
      await c.load();
      expect(c.sharedScreensEnabled, isNull);
      expect(c.error, isNull);
      expect(c.accounts, isNotEmpty);
    },
  );

  test(
    'setApps on an account that follows the default keeps it following when the apps are the default (#5132)',
    () async {
      defaultApps = ['files', 'chat'];
      users = [
        const UserAccount(id: 1, username: 'ada', isAdmin: true),
        const UserAccount(id: 2, username: 'bob', apps: ['files', 'chat']),
        const UserAccount(
          id: 3,
          username: 'cy',
          apps: ['files', 'chat'],
          appsCustomized: true,
        ),
      ];
      final c = controller();
      await c.load();
      calls.clear();

      // Saved unchanged: nothing to send.
      expect(
        await c.setApps('bob', const {GrantableApp.chat, GrantableApp.files}),
        isNull,
      );
      expect(calls, isEmpty);

      // Only the opening app changed: sent without the apps.
      expect(
        await c.setApps(
          'bob',
          const {GrantableApp.chat, GrantableApp.files},
          updateLandingApp: true,
          landingApp: GrantableApp.chat,
        ),
        isNull,
      );
      expect(calls, ['setApps bob null updateLanding=chat', 'list']);
      calls.clear();

      // Different apps customize it; a customized account keeps its own.
      expect(await c.setApps('bob', const {GrantableApp.files}), isNull);
      expect(
        await c.setApps('cy', const {GrantableApp.files, GrantableApp.chat}),
        isNull,
      );
      expect(calls, [
        'setApps bob [files]',
        'list',
        'setApps cy [files, chat]',
        'list',
      ]);
    },
  );

  test(
    'maps apps through itemFor and appsFor, approves with apps, and saves setApps',
    () async {
      users = [
        const UserAccount(
          id: 1,
          username: 'ada',
          isAdmin: true,
          apps: ['chat', 'photos'],
        ),
        const UserAccount(id: 2, username: 'bob', apps: []),
      ];
      final c = controller();
      await c.load();
      calls.clear();

      expect(c.accounts.first.apps, {GrantableApp.photos, GrantableApp.chat});
      expect(c.accounts.last.apps, isEmpty);
      expect(c.appsFor('ada'), {GrantableApp.photos, GrantableApp.chat});
      expect(c.appsFor('bob'), isEmpty);
      expect(c.appsFor('nobody'), isNull);

      expect(
        await c.approve(
          'cy',
          apps: const {GrantableApp.files, GrantableApp.chat},
        ),
        isNull,
      );
      expect(await c.setApps('ada', const {GrantableApp.vault}), isNull);
      expect(calls, [
        'approve cy [files, chat]',
        'list',
        'setApps ada [vault]',
        'list',
      ]);
    },
  );

  test(
    'marks account busy during setApps and keeps failure without reloading',
    () async {
      final gate = Completer<List<String>>();
      final c = controller(
        setUserApps: (_, _, {updateLandingApp = false, landingApp}) =>
            gate.future,
      );

      final pending = c.setApps('bob', const {GrantableApp.chat});
      expect(c.busyUsernames, {'bob'});
      expect(await c.setApps('bob', const {GrantableApp.files}), isNull);

      gate.completeError(const MessageException('unknown app id'));
      final err = await pending;
      expect(err, isA<MessageException>());
      expect(c.busyUsernames, isEmpty);
      expect(calls, isEmpty);
    },
  );

  test(
    'maps landingApp through itemFor and landingAppFor and forwards updates (#4120)',
    () async {
      users = [
        const UserAccount(
          id: 1,
          username: 'ada',
          isAdmin: true,
          apps: ['files', 'chat'],
          landingApp: 'chat',
        ),
        const UserAccount(id: 2, username: 'bob', apps: ['files']),
      ];
      final c = controller();
      await c.load();
      calls.clear();

      expect(c.accounts.first.landingApp, GrantableApp.chat);
      expect(c.accounts.last.landingApp, isNull);
      expect(c.landingAppFor('ada'), GrantableApp.chat);
      expect(c.landingAppFor('bob'), isNull);
      expect(c.landingAppFor('nobody'), isNull);

      expect(
        await c.create(
          const CreateUserInput(
            username: 'dee',
            password: 'hunter2hunter2',
            apps: {GrantableApp.files, GrantableApp.photos},
            landingApp: GrantableApp.photos,
          ),
        ),
        isTrue,
      );
      expect(
        await c.approve(
          'cy',
          apps: const {GrantableApp.files, GrantableApp.chat},
          landingApp: GrantableApp.chat,
        ),
        isNull,
      );
      expect(
        await c.setApps(
          'ada',
          const {GrantableApp.files},
          updateLandingApp: true,
          landingApp: null,
        ),
        isNull,
      );

      expect(calls, [
        'create dee [files, photos] landing=photos',
        'list',
        'approve cy [files, chat] landing=chat',
        'list',
        'setApps ada [files] updateLanding=null',
        'list',
      ]);
    },
  );

  // #5132: the Quark-wide default apps.
  group('default apps', () {
    test('loads them, and maps whether each account follows them', () async {
      defaultApps = const ['files', 'chat'];
      users = [
        ada,
        const UserAccount(
          id: 2,
          username: 'bob',
          apps: ['photos'],
          appsCustomized: true,
        ),
      ];
      final c = controller();

      await c.load();

      expect(c.defaultApps, {GrantableApp.files, GrantableApp.chat});
      expect(c.accounts.map((a) => (a.username, a.appsCustomized)), [
        ('ada', false),
        ('bob', true),
      ]);
    });

    test('a failed read hides them but not the accounts', () async {
      final c = controller(defaultAppsError: Exception('boom'));

      await c.load();

      expect(c.defaultApps, isNull);
      expect(c.error, isNull);
      expect(c.accounts, hasLength(2));
    });

    test('saves them, then reloads', () async {
      final c = controller();
      await c.load();
      calls.clear();

      final error = await c.setDefaultApps({GrantableApp.vault});

      expect(error, isNull);
      expect(calls, ['setDefaultApps [vault]', 'list']);
      expect(c.defaultApps, {GrantableApp.vault});
    });

    test('a refused save leaves them as they were', () async {
      const refusal = MessageException('nope');
      defaultApps = const ['files'];
      final c = controller(actionError: refusal);
      await c.load();

      expect(await c.setDefaultApps({GrantableApp.vault}), same(refusal));
      expect(c.defaultApps, {GrantableApp.files});
    });

    test(
      'creates and approves with exactly the default apps by leaving them out',
      () async {
        defaultApps = const ['files', 'chat'];
        final c = controller();
        await c.load();
        calls.clear();

        await c.create(
          const CreateUserInput(
            username: 'dee',
            password: 'hunter2hunter2',
            apps: {GrantableApp.chat, GrantableApp.files},
          ),
        );
        await c.create(
          const CreateUserInput(
            username: 'eve',
            password: 'hunter2hunter2',
            apps: {GrantableApp.chat},
          ),
        );
        await c.approve(
          'cy',
          apps: const {GrantableApp.files, GrantableApp.chat},
        );
        await c.approve('cy', apps: const {GrantableApp.files});

        expect(calls, [
          'create dee',
          'list',
          'create eve [chat]',
          'list',
          'approve cy',
          'list',
          'approve cy [files]',
          'list',
        ]);
      },
    );
  });
}
