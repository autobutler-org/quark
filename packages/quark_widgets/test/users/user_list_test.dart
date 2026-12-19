import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The accounts list on the Users page (#1662). The part worth guarding is
/// which actions each row offers: none on your own row, promote only for an
/// active non-admin, demote only for an admin.
void main() {
  const users = [
    UserAccountItem(username: 'ada', isAdmin: true),
    UserAccountItem(username: 'bob'),
    UserAccountItem(username: 'cy', status: UserAccountStatus.disabled),
  ];

  /// The list in a scroll view, the way a page hosts it.
  Widget scrolling(Widget list) => SingleChildScrollView(child: list);

  Future<void> openMenu(WidgetTester tester, String username) async {
    await tester.tap(find.byKey(ValueKey('user_menu_$username')));
    await tester.pumpAndSettle();
  }

  testWidgets('shows a spinner while loading and no rows', (tester) async {
    await pumpAt(tester, const UserList(users: users, isLoading: true));

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(const ValueKey('user_row_ada')), findsNothing);
    expect(find.text('No accounts yet'), findsNothing);
  });

  testWidgets('shows the empty copy when there are no accounts', (
    tester,
  ) async {
    await pumpAt(tester, const UserList(users: []));

    expect(find.text('No accounts yet'), findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);
  });

  testBothViewports('renders one row per account with what it is', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const UserList(users: users, selfUsername: 'ada'),
      size: size,
    );

    for (final user in users) {
      expect(find.byKey(ValueKey('user_row_${user.username}')), findsOneWidget);
    }
    expect(find.text('You · Admin'), findsOneWidget);
    expect(find.text('Disabled'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says when an account has a short recovery phrase (#3183)', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const UserList(
        users: [
          UserAccountItem(username: 'eve', shortRecoveryPhrase: true),
          UserAccountItem(username: 'bob'),
        ],
      ),
    );

    expect(find.text('Short recovery phrase'), findsOneWidget);
  });

  testWidgets('offers promote for an active non-admin', (tester) async {
    final promoted = <String>[];
    await pumpAt(
      tester,
      UserList(
        users: users,
        onPromote: promoted.add,
        onDemote: (_) => fail('demote offered to a non-admin'),
      ),
    );

    await openMenu(tester, 'bob');
    expect(find.byKey(const ValueKey('user_action_demote_bob')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('user_action_promote_bob')));
    await tester.pumpAndSettle();

    expect(promoted, ['bob']);
  });

  testWidgets('offers demote for an admin', (tester) async {
    final demoted = <String>[];
    await pumpAt(
      tester,
      UserList(users: users, onPromote: (_) {}, onDemote: demoted.add),
    );

    await openMenu(tester, 'ada');
    expect(find.byKey(const ValueKey('user_action_promote_ada')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('user_action_demote_ada')));
    await tester.pumpAndSettle();

    expect(demoted, ['ada']);
  });

  testWidgets('a disabled account cannot be promoted, so it has no menu', (
    tester,
  ) async {
    await pumpAt(tester, UserList(users: users, onPromote: (_) {}));

    expect(find.byKey(const ValueKey('user_menu_cy')), findsNothing);
  });

  testWidgets('no callbacks means no menus', (tester) async {
    await pumpAt(tester, const UserList(users: users));

    expect(find.byType(PopupMenuButton<VoidCallback>), findsNothing);
  });

  testWidgets('disables an active account and enables a disabled one', (
    tester,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      UserList(
        users: users,
        onDisable: (u) => events.add('disable $u'),
        onEnable: (u) => events.add('enable $u'),
      ),
    );

    await openMenu(tester, 'bob');
    expect(find.byKey(const ValueKey('user_action_enable_bob')), findsNothing);
    expect(find.text('Disable'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('user_action_disable_bob')));
    await tester.pumpAndSettle();

    await openMenu(tester, 'cy');
    expect(find.byKey(const ValueKey('user_action_disable_cy')), findsNothing);
    expect(find.text('Enable'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('user_action_enable_cy')));
    await tester.pumpAndSettle();

    expect(events, ['disable bob', 'enable cy']);
  });

  testWidgets('offers delete on every account but your own', (tester) async {
    final deleted = <String>[];
    await pumpAt(
      tester,
      UserList(users: users, selfUsername: 'ada', onDelete: deleted.add),
    );

    expect(find.byKey(const ValueKey('user_menu_ada')), findsNothing);
    for (final name in ['bob', 'cy']) {
      await openMenu(tester, name);
      await tester.tap(find.byKey(ValueKey('user_action_delete_$name')));
      await tester.pumpAndSettle();
    }

    expect(deleted, ['bob', 'cy']);
  });

  testWidgets('offers Message on active accounts but your own (#2423)', (
    tester,
  ) async {
    final messaged = <String>[];
    await pumpAt(
      tester,
      UserList(users: users, selfUsername: 'ada', onMessage: messaged.add),
    );

    expect(find.byKey(const ValueKey('user_menu_ada')), findsNothing);
    expect(
      find.byKey(const ValueKey('user_menu_cy')),
      findsNothing,
      reason: 'a disabled account has no one to message',
    );
    await openMenu(tester, 'bob');
    await tester.tap(find.byKey(const ValueKey('user_action_message_bob')));
    await tester.pumpAndSettle();
    expect(messaged, ['bob']);
  });

  testWidgets('emits every documented action key for another admin', (
    tester,
  ) async {
    await pumpAt(
      tester,
      UserList(
        users: const [UserAccountItem(username: 'grace', isAdmin: true)],
        onPromote: (_) {},
        onDemote: (_) {},
        onDisable: (_) {},
        onEnable: (_) {},
        onDelete: (_) {},
        onMessage: (_) {},
      ),
    );

    await openMenu(tester, 'grace');
    for (final action in ['message', 'demote', 'disable', 'delete']) {
      expect(
        find.byKey(ValueKey('user_action_${action}_grace')),
        findsOneWidget,
        reason: '$action is missing',
      );
    }
    // An admin is not promoted again, and an active account is not turned on.
    expect(
      find.byKey(const ValueKey('user_action_promote_grace')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('user_action_enable_grace')),
      findsNothing,
    );
  });

  testWidgets('an account with an action in flight shows progress', (
    tester,
  ) async {
    await pumpAt(
      tester,
      UserList(
        users: users,
        busyUsernames: const {'bob'},
        onPromote: (_) {},
        onDemote: (_) {},
      ),
    );

    expect(find.byKey(const ValueKey('user_menu_bob')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('user_row_bob')),
        matching: find.byType(QuarkLoader),
      ),
      findsOneWidget,
    );
  });

  testWidgets('every menu button names itself', (tester) async {
    await pumpAt(
      tester,
      UserList(users: users, onPromote: (_) {}, onDemote: (_) {}),
    );

    for (final button in tester.widgetList<PopupMenuButton<VoidCallback>>(
      find.byType(PopupMenuButton<VoidCallback>),
    )) {
      expect(button.tooltip, isNotNull, reason: 'an icon alone says nothing');
    }
  });

  testBothViewports('survives a long name and a long list', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      scrolling(
        UserList(
          users: [
            for (var i = 0; i < 100; i++)
              UserAccountItem(username: 'user$i${'x' * 60}', isAdmin: i.isOdd),
          ],
          onPromote: (_) {},
          onDemote: (_) {},
        ),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: delete reads in the error color', (tester) async {
      await pumpAt(
        tester,
        UserList(users: users, onDelete: (_) {}),
        brightness: brightness,
      );

      await openMenu(tester, 'bob');
      final text = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const ValueKey('user_action_delete_bob')),
          matching: find.text('Delete'),
        ),
      );
      expect(text.style?.color, tokens.error);
    });

    testWidgets('$label: the error reads in the error color', (tester) async {
      await pumpAt(
        tester,
        const UserList(users: users, error: 'Nope.'),
        brightness: brightness,
      );

      expect(
        tester.widget<Text>(find.text('Nope.')).style?.color,
        tokens.error,
      );
      expect(find.byKey(const ValueKey('user_row_ada')), findsNothing);
      expect(find.byType(QuarkLoader), findsNothing);
    });
  }

  group('right-click (#2276)', () {
    List<String> labels(WidgetTester tester) => [
      for (final item in tester.widgetList<PopupMenuItem<int>>(
        find.byType(PopupMenuItem<int>),
      ))
        (item.key! as ValueKey<String>).value,
    ];

    testBothViewports('opens the same menu as the button, at the pointer', (
      tester,
      size,
    ) async {
      final deleted = <String>[];
      await pumpAt(
        tester,
        scrolling(
          UserList(
            users: users,
            selfUsername: 'ada',
            onPromote: (_) {},
            onDisable: (_) {},
            onDelete: deleted.add,
          ),
        ),
        size: size,
      );
      await openMenu(tester, 'bob');
      final fromButton = labels(tester);
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();

      final row = tester.getCenter(find.byKey(const ValueKey('user_row_bob')));
      await tester.tapAt(row, buttons: kSecondaryButton);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(labels(tester), fromButton);
      expect(fromButton, isNotEmpty);
      await tester.tap(find.byKey(const ValueKey('user_action_delete_bob')));
      await tester.pumpAndSettle();
      expect(deleted, ['bob']);
    });

    testWidgets('opens nothing on your own row', (tester) async {
      await pumpAt(
        tester,
        scrolling(
          UserList(users: users, selfUsername: 'ada', onDelete: (_) {}),
        ),
      );

      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('user_row_ada'))),
        buttons: kSecondaryButton,
      );
      await tester.pumpAndSettle();

      expect(find.byType(PopupMenuItem<int>), findsNothing);
    });
  });

  // #2483: a menu opened from the last row on screen must show every action
  // inside the window, not run off the bottom of it.
  testBothViewports('keeps a bottom row menu on screen', (tester, size) async {
    final many = [
      for (var i = 0; i < 40; i++) UserAccountItem(username: 'u$i'),
    ];
    await pumpAt(
      tester,
      scrolling(
        UserList(
          users: many,
          onPromote: (_) {},
          onDisable: (_) {},
          onDelete: (_) {},
        ),
      ),
      size: size,
    );
    final screen = Offset.zero & size;
    // The last row whose menu button is wholly inside the window.
    final lowest = many.map((user) => user.username).lastWhere((name) {
      final button = find.byKey(ValueKey('user_menu_$name'));
      return button.evaluate().isNotEmpty &&
          screen.contains(tester.getBottomLeft(button));
    });

    await openMenu(tester, lowest);

    for (final action in ['promote', 'disable', 'delete']) {
      final entry = tester.getRect(
        find.byKey(ValueKey('user_action_${action}_$lowest')),
      );
      expect(
        screen.contains(entry.topLeft) && screen.contains(entry.bottomRight),
        isTrue,
        reason: '$action at $entry is outside $screen',
      );
    }
  });

  testBothViewports(
    'says who follows the default apps and who has their own (#5132)',
    (tester, size) async {
      await pumpAt(
        tester,
        const UserList(
          users: [
            UserAccountItem(username: 'ada', isAdmin: true),
            UserAccountItem(
              username: 'bob',
              apps: {
                GrantableApp.vault,
                GrantableApp.photos,
                GrantableApp.chat,
              },
              appsCustomized: true,
            ),
            UserAccountItem(
              username: 'cy',
              status: UserAccountStatus.disabled,
              apps: {},
              appsCustomized: true,
            ),
            UserAccountItem(username: 'dee', appsCustomized: true),
          ],
          selfUsername: 'ada',
        ),
        size: size,
      );

      expect(tester.takeException(), isNull);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('user_row_ada')),
          matching: find.text('Default apps'),
        ),
        findsOneWidget,
      );
      expect(find.text('Own apps: Photos, Chat, Vault'), findsOneWidget);
      expect(find.text('Own apps: none'), findsOneWidget);
      expect(find.text('Own apps: all'), findsOneWidget);
    },
  );

  testWidgets(
    'offers Use default apps only on an account with its own (#5132)',
    (tester) async {
      final reset = <String>[];
      await pumpAt(
        tester,
        UserList(
          users: const [
            UserAccountItem(
              username: 'ada',
              isAdmin: true,
              appsCustomized: true,
            ),
            UserAccountItem(username: 'bob'),
          ],
          selfUsername: 'ada',
          onEditApps: (_) {},
          onResetApps: reset.add,
        ),
      );

      await openMenu(tester, 'bob');
      expect(
        find.byKey(const ValueKey('user_action_reset_apps_bob')),
        findsNothing,
      );
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();

      // The signed-in admin can reset their own apps too.
      await openMenu(tester, 'ada');
      await tester.tap(
        find.byKey(const ValueKey('user_action_reset_apps_ada')),
      );
      await tester.pumpAndSettle();

      expect(reset, ['ada']);
    },
  );

  testWidgets(
    'shows Opens on when landingApp is granted and omits when revoked',
    (tester) async {
      await pumpAt(
        tester,
        const UserList(
          users: [
            UserAccountItem(
              username: 'ada',
              isAdmin: true,
              landingApp: GrantableApp.chat,
            ),
            UserAccountItem(
              username: 'bob',
              apps: {GrantableApp.photos, GrantableApp.chat},
              appsCustomized: true,
              landingApp: GrantableApp.chat,
            ),
            UserAccountItem(
              username: 'cy',
              apps: {GrantableApp.files},
              appsCustomized: true,
              landingApp: GrantableApp.chat,
            ),
          ],
        ),
      );

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('user_row_ada')),
          matching: find.text('Default apps · Opens on Chat'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('user_row_bob')),
          matching: find.text('Own apps: Photos, Chat · Opens on Chat'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('user_row_cy')),
          matching: find.textContaining('Opens on'),
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'offers Edit apps on other accounts and on selfUsername (#4118)',
    (tester) async {
      final edited = <String>[];
      await pumpAt(
        tester,
        UserList(
          users: users,
          selfUsername: 'ada',
          onMessage: (_) {},
          onEditApps: edited.add,
          onPromote: (_) {},
          onDemote: (_) {},
          onDisable: (_) {},
          onEnable: (_) {},
          onDelete: (_) {},
        ),
      );

      // Signed-in admin's own row offers only Edit apps.
      await openMenu(tester, 'ada');
      expect(
        find.byKey(const ValueKey('user_action_apps_ada')),
        findsOneWidget,
      );
      for (final forbidden in [
        'message',
        'promote',
        'demote',
        'disable',
        'enable',
        'delete',
      ]) {
        expect(
          find.byKey(ValueKey('user_action_${forbidden}_ada')),
          findsNothing,
        );
      }
      await tester.tap(find.byKey(const ValueKey('user_action_apps_ada')));
      await tester.pumpAndSettle();

      // Active and disabled accounts also offer Edit apps without disturbing
      // admin/disable actions.
      await openMenu(tester, 'bob');
      expect(
        find.byKey(const ValueKey('user_action_apps_bob')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('user_action_promote_bob')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('user_action_apps_bob')));
      await tester.pumpAndSettle();

      await openMenu(tester, 'cy');
      await tester.tap(find.byKey(const ValueKey('user_action_apps_cy')));
      await tester.pumpAndSettle();

      expect(edited, ['ada', 'bob', 'cy']);
    },
  );

  testWidgets('right-click on selfUsername offers only Edit apps (#4118)', (
    tester,
  ) async {
    final edited = <String>[];
    await pumpAt(
      tester,
      scrolling(
        UserList(
          users: users,
          selfUsername: 'ada',
          onEditApps: edited.add,
          onDelete: (_) {},
        ),
      ),
    );

    await tester.tapAt(
      tester.getCenter(find.byKey(const ValueKey('user_row_ada'))),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('user_action_apps_ada')), findsOneWidget);
    expect(find.byKey(const ValueKey('user_action_delete_ada')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('user_action_apps_ada')));
    await tester.pumpAndSettle();
    expect(edited, ['ada']);
  });
}
