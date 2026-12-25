import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/settings/settings_account_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart'
    show expectTapTargetGuidelines, narrowViewport, setViewport, wideViewport;

/// #2474: a member who opened Settings → Account found Sign out and a row
/// that only led to deleting their account, with no word on who manages
/// accounts. The tab now says an admin does, and gives an admin a row to the
/// Users page where that happens.
void main() {
  final usersRow = find.byKey(const ValueKey('settings_account_users'));
  final adminNote = find.byKey(const ValueKey('settings_account_admin_note'));
  final changePasswordRow = find.byKey(
    const ValueKey('settings_account_change_password'),
  );
  final newPhraseButton = find.byKey(
    const ValueKey('new_recovery_phrase_button'),
  );
  final newPhraseRow = find.byKey(
    const ValueKey('settings_account_new_recovery_phrase'),
  );

  Future<List<String>> pumpTab(
    WidgetTester tester, {
    required bool isAdmin,
    bool signedIn = true,
    bool shortRecoveryPhrase = false,
    bool canConnectPhone = false,
    Size size = wideViewport,
  }) async {
    setViewport(tester, size);
    final calls = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsAccountTab(
            signedIn: signedIn,
            isAdmin: isAdmin,
            onSignOut: () => calls.add('sign out'),
            onChangePassword: () => calls.add('change password'),
            shortRecoveryPhrase: shortRecoveryPhrase,
            onNewRecoveryPhrase: () => calls.add('new recovery phrase'),
            onOpenAccountAndData: () => calls.add('account and data'),
            onOpenUsers: () => calls.add('users'),
            onConnectPhone: canConnectPhone
                ? () => calls.add('connect phone')
                : null,
          ),
        ),
      ),
    );
    return calls;
  }

  testWidgets('a member is told an admin manages accounts', (tester) async {
    await pumpTab(tester, isAdmin: false);

    expect(tester.takeException(), isNull);
    expect(adminNote, findsOneWidget);
    expect(find.text('Accounts are managed by an admin'), findsOneWidget);
    expect(usersRow, findsNothing);
  });

  testWidgets('an admin gets a row to Users', (tester) async {
    final calls = await pumpTab(tester, isAdmin: true);

    expect(tester.takeException(), isNull);
    expect(adminNote, findsNothing);
    await tester.ensureVisible(usersRow);
    await tester.tap(usersRow);
    expect(calls, ['users']);
  });

  // #3022: changing a password is the account owner's to do, so the row is
  // there for a member as much as for an admin.
  for (final isAdmin in [false, true]) {
    testWidgets('${isAdmin ? 'an admin' : 'a member'} gets a Change '
        'password row', (tester) async {
      final calls = await pumpTab(tester, isAdmin: isAdmin);

      expect(tester.takeException(), isNull);
      expect(find.text('Change password'), findsOneWidget);
      expect(
        find.ancestor(of: changePasswordRow, matching: find.byType(Tooltip)),
        findsWidgets,
      );
      await tester.ensureVisible(changePasswordRow);
      await tester.tap(changePasswordRow);
      expect(calls, ['change password']);
    });
  }

  // #3183: an account still on a short phrase is asked to make a new one.
  testWidgets('a short recovery phrase gets a prompt', (tester) async {
    final calls = await pumpTab(
      tester,
      isAdmin: false,
      shortRecoveryPhrase: true,
    );

    expect(tester.takeException(), isNull);
    expect(
      find.text('Your recovery phrase is short; make a new one.'),
      findsOneWidget,
    );
    await tester.ensureVisible(newPhraseButton);
    await tester.tap(newPhraseButton);
    expect(calls, ['new recovery phrase']);
  });

  testWidgets('a full-length recovery phrase gets no prompt', (tester) async {
    await pumpTab(tester, isAdmin: false);

    expect(newPhraseButton, findsNothing);
  });

  // #5225: a lost phrase, or an envelope that should stop working, needs a
  // new phrase whatever the length of the old one.
  for (final shortRecoveryPhrase in [false, true]) {
    testWidgets('a New recovery phrase row is there when the phrase is '
        '${shortRecoveryPhrase ? 'short' : 'full length'}', (tester) async {
      final calls = await pumpTab(
        tester,
        isAdmin: false,
        shortRecoveryPhrase: shortRecoveryPhrase,
      );

      expect(tester.takeException(), isNull);
      expect(
        find.ancestor(of: newPhraseRow, matching: find.byType(Tooltip)),
        findsWidgets,
      );
      await tester.ensureVisible(newPhraseRow);
      await tester.tap(newPhraseRow);
      expect(calls, ['new recovery phrase']);
    });
  }

  testWidgets('nobody signed in has no password to change', (tester) async {
    await pumpTab(tester, isAdmin: false, signedIn: false);

    expect(tester.takeException(), isNull);
    expect(changePasswordRow, findsNothing);
    expect(newPhraseRow, findsNothing);
    expect(find.text('Not signed in'), findsOneWidget);
  });

  testWidgets('groups sign-in actions under Sign-in & security', (
    tester,
  ) async {
    await pumpTab(tester, isAdmin: false);

    expect(tester.takeException(), isNull);
    expect(find.text('Sign-in & security'), findsOneWidget);
  });

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets(
      'uses flat hairline rows while keeping single-object cards at $size',
      (tester) async {
        setViewport(tester, size);
        await tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
            home: Scaffold(
              body: SettingsAccountTab(
                signedIn: true,
                isAdmin: true,
                shortRecoveryPhrase: true,
                onSignOut: () {},
                onChangePassword: () {},
                onNewRecoveryPhrase: () {},
                onOpenAccountAndData: () {},
                onOpenUsers: () {},
              ),
            ),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(
          find.ancestor(of: changePasswordRow, matching: find.byType(Card)),
          findsNothing,
        );
        expect(
          find.ancestor(of: find.text('Sign out'), matching: find.byType(Card)),
          findsNothing,
        );
        expect(
          find.ancestor(of: usersRow, matching: find.byType(Card)),
          findsNothing,
        );
        expect(
          find.ancestor(
            of: find.byKey(const ValueKey('settings_account_and_data')),
            matching: find.byType(Card),
          ),
          findsNothing,
        );
        expect(
          find.ancestor(of: newPhraseRow, matching: find.byType(Card)),
          findsNothing,
        );
        expect(
          find.ancestor(of: newPhraseButton, matching: find.byType(Card)),
          findsOneWidget,
        );
        expect(find.byType(Divider), findsNWidgets(2));
        await expectTapTargetGuidelines(tester);
      },
    );
  }

  testWidgets(
    'places chatNickname right below profile and omits fallback Sign out',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsAccountTab(
              signedIn: true,
              isAdmin: false,
              profile: const Text('PROFILE_CARD'),
              chatNickname: const Text('CHAT_NICKNAME'),
              onSignOut: () {},
              onChangePassword: () {},
              onNewRecoveryPhrase: () {},
              onOpenAccountAndData: () {},
              onOpenUsers: () {},
            ),
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('settings_account_sign_out')),
        findsNothing,
      );
      expect(
        tester.getTopLeft(find.text('CHAT_NICKNAME')).dy,
        greaterThan(tester.getTopLeft(find.text('PROFILE_CARD')).dy),
      );
      expect(
        tester.getTopLeft(find.text('Sign-in & security')).dy,
        greaterThan(tester.getTopLeft(find.text('CHAT_NICKNAME')).dy),
      );
    },
  );

  testWidgets('Account and data subtitle does not advertise Reset this Quark', (
    tester,
  ) async {
    for (final isAdmin in [false, true]) {
      await pumpTab(tester, isAdmin: isAdmin);
      expect(find.textContaining('reset this Quark'), findsNothing);
      expect(find.text('Import data or delete your account'), findsOneWidget);
    }
  });

  // #2345: in a browser the tab offers a QR code a phone scans to sign in.
  testWidgets('Connect a phone shows only when given', (tester) async {
    final connectRow = find.byKey(
      const ValueKey('settings_account_connect_phone'),
    );
    await pumpTab(tester, isAdmin: false);
    expect(connectRow, findsNothing);

    final calls = await pumpTab(tester, isAdmin: false, canConnectPhone: true);
    expect(tester.takeException(), isNull);
    await tester.tap(connectRow);
    expect(calls, ['connect phone']);
  });
}
