import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Adding an account from the Users page (#1873). The Quark refuses a
/// username outside its rule with 400, so the dialog checks the same rule
/// before anything is sent, and never rewrites what was typed.
void main() {
  Future<List<CreateUserInput>> pumpDialog(
    WidgetTester tester, {
    Size size = wideViewport,
    List<String>? events,
    bool isSubmitting = false,
    String? error,
    Brightness brightness = Brightness.dark,
  }) async {
    final submitted = <CreateUserInput>[];
    await pumpAt(
      tester,
      CreateUserDialog(
        onSubmit: submitted.add,
        onCancel: () => events?.add('cancel'),
        isSubmitting: isSubmitting,
        error: error,
      ),
      size: size,
      brightness: brightness,
    );
    return submitted;
  }

  Future<void> fill(
    WidgetTester tester, {
    String username = 'bob',
    String password = 'correct horse',
    String? confirm,
  }) async {
    await tester.enterText(
      find.byKey(const ValueKey('create_user_username')),
      username,
    );
    await tester.enterText(
      find.byKey(const ValueKey('create_user_password')),
      password,
    );
    await tester.enterText(
      find.byKey(const ValueKey('create_user_confirm')),
      confirm ?? password,
    );
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.ensureVisible(
      find.byKey(const ValueKey('create_user_submit')),
    );
    await tester.tap(find.byKey(const ValueKey('create_user_submit')));
    await tester.pump();
  }

  testBothViewports('hands back what was typed', (tester, size) async {
    final submitted = await pumpDialog(tester, size: size);

    await fill(tester, username: 'cy.lee');
    await submit(tester);

    expect(submitted, const [
      CreateUserInput(username: 'cy.lee', password: 'correct horse'),
    ]);
    expect(tester.takeException(), isNull);
  });

  for (final bad in ['Bob', '.bob', 'bo b', 'a/b', 'x' * 33]) {
    testWidgets('refuses the username "$bad" before sending anything', (
      tester,
    ) async {
      final submitted = await pumpDialog(tester, size: narrowViewport);

      await fill(tester, username: bad);
      await submit(tester);

      expect(submitted, isEmpty);
      expect(
        find.textContaining('Use up to 32 lowercase letters'),
        findsOneWidget,
      );
      // Never silently lowercased.
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('create_user_username')),
            )
            .controller
            ?.text,
        bad,
      );
    });
  }

  testWidgets('refuses a short password and a mismatched confirm', (
    tester,
  ) async {
    final submitted = await pumpDialog(tester);

    await fill(tester, password: 'short', confirm: 'shirt');
    await submit(tester);

    expect(submitted, isEmpty);
    expect(find.text('Password must be at least 8 characters'), findsOneWidget);
    expect(find.text('Passwords do not match'), findsOneWidget);
  });

  // A Form-level onUserInteraction validated every field as soon as one was
  // typed in, so the password errors appeared under fields nobody had
  // reached yet (#2481).
  testWidgets('a field stays silent until it has been used', (tester) async {
    await pumpDialog(tester);

    await tester.enterText(
      find.byKey(const ValueKey('create_user_username')),
      'bob',
    );
    await tester.pump();
    expect(find.text('Password is required'), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('create_user_password')),
      'correct horse',
    );
    await tester.pump();
    expect(find.text('Passwords do not match'), findsNothing);

    final confirm = find.byKey(const ValueKey('create_user_confirm'));
    await tester.enterText(confirm, 'correct');
    await tester.pump();
    expect(find.text('Passwords do not match'), findsOneWidget);

    await tester.enterText(confirm, 'correct horse');
    await tester.pump();
    expect(find.text('Passwords do not match'), findsNothing);
  });

  testWidgets('submitting an untouched form names every empty field', (
    tester,
  ) async {
    final submitted = await pumpDialog(tester);

    await submit(tester);

    expect(submitted, isEmpty);
    expect(find.text('Username is required'), findsOneWidget);
    expect(find.text('Password is required'), findsOneWidget);
  });

  testWidgets('cancels through its key', (tester) async {
    final events = <String>[];
    await pumpDialog(tester, events: events);

    await tester.tap(find.byKey(const ValueKey('create_user_cancel')));
    await tester.pump();

    expect(events, ['cancel']);
  });

  testWidgets('holds both buttons while submitting', (tester) async {
    final events = <String>[];
    final submitted = await pumpDialog(
      tester,
      isSubmitting: true,
      events: events,
    );

    await fill(tester);
    await submit(tester);
    await tester.tap(find.byKey(const ValueKey('create_user_cancel')));
    await tester.pump();

    expect(submitted, isEmpty);
    expect(events, isEmpty);
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('create_user_app_files')),
          )
          .onChanged,
      isNull,
    );
  });

  testWidgets('the length helper stays single while the password is typed', (
    tester,
  ) async {
    await pumpDialog(tester);

    final password = find.byKey(const ValueKey('create_user_password'));
    await tester.enterText(password, 'short');
    await tester.pump();
    expect(find.textContaining('At least 8 characters'), findsOneWidget);

    await tester.enterText(password, 'abcdefghijkl1!');
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('At least 8 characters'), findsOneWidget);
    expect(find.textContaining('At least 8 characters'), findsOneWidget);
    expect(find.byType(PasswordStrengthBar), findsOneWidget);
    expect(find.text('Very strong'), findsOneWidget);
  });

  testWidgets(
    'lists all nine apps on by default and lets admin turn them off',
    (tester) async {
      final submitted = <CreateUserInput>[];
      await pumpAt(
        tester,
        CreateUserDialog(onSubmit: submitted.add, onCancel: () {}),
      );

      expect(find.text(AccountAppsPicker.explanation), findsOneWidget);
      for (final app in GrantableApp.values) {
        final tile = tester.widget<SwitchListTile>(
          find.byKey(ValueKey('create_user_app_${app.id}')),
        );
        expect(tile.value, isTrue);
      }

      await fill(tester, username: 'dee');
      await tester.pumpAndSettle();
      for (final app in GrantableApp.values) {
        if (app == GrantableApp.chat) continue;
        final tile = find.byKey(ValueKey('create_user_app_${app.id}'));
        await tester.ensureVisible(tile);
        await tester.pump();
        await tester.tap(tile);
        await tester.pump();
      }
      await submit(tester);

      expect(submitted, const [
        CreateUserInput(
          username: 'dee',
          password: 'correct horse',
          apps: {GrantableApp.chat},
        ),
      ]);
    },
  );

  testWidgets('starts from initialApps, the default apps (#5132)', (
    tester,
  ) async {
    final submitted = <CreateUserInput>[];
    await pumpAt(
      tester,
      CreateUserDialog(
        initialApps: const {GrantableApp.files, GrantableApp.chat},
        onSubmit: submitted.add,
        onCancel: () {},
      ),
    );

    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('create_user_app_photos')),
          )
          .value,
      isFalse,
    );
    await fill(tester, username: 'eve');
    await submit(tester);

    expect(submitted, const [
      CreateUserInput(
        username: 'eve',
        password: 'correct horse',
        apps: {GrantableApp.files, GrantableApp.chat},
      ),
    ]);
  });

  testWidgets('allows turning every app off when adding a user', (
    tester,
  ) async {
    final submitted = <CreateUserInput>[];
    await pumpAt(
      tester,
      CreateUserDialog(onSubmit: submitted.add, onCancel: () {}),
    );

    await fill(tester, username: 'none');
    await tester.pumpAndSettle();
    for (final app in GrantableApp.values) {
      final tile = find.byKey(ValueKey('create_user_app_${app.id}'));
      await tester.ensureVisible(tile);
      await tester.pump();
      await tester.tap(tile);
      await tester.pump();
    }
    await submit(tester);

    expect(submitted, const [
      CreateUserInput(username: 'none', password: 'correct horse', apps: {}),
    ]);
  });

  testWidgets('picks a landingApp and resets to Automatic when toggled off', (
    tester,
  ) async {
    final submitted = <CreateUserInput>[];
    await pumpAt(
      tester,
      CreateUserDialog(onSubmit: submitted.add, onCancel: () {}),
    );

    await fill(tester, username: 'dee');
    final picker = find.byKey(const ValueKey('create_user_landing_app'));
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chat').last);
    await tester.pumpAndSettle();

    expect(
      tester.widget<QuarkDropdownField<String>>(picker).initialValue,
      GrantableApp.chat.id,
    );

    // Turning Chat off resets the opening-app picker back to Automatic.
    final chatTile = find.byKey(const ValueKey('create_user_app_chat'));
    await tester.ensureVisible(chatTile);
    await tester.tap(chatTile);
    await tester.pumpAndSettle();

    expect(
      tester.widget<QuarkDropdownField<String>>(picker).initialValue,
      LandingAppPicker.automatic,
    );

    // Pick Photos and submit.
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Photos').last);
    await tester.pumpAndSettle();

    await submit(tester);

    expect(submitted, [
      CreateUserInput(
        username: 'dee',
        password: 'correct horse',
        apps: GrantableApp.all.difference({GrantableApp.chat}),
        landingApp: GrantableApp.photos,
      ),
    ]);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: the refusal reads in the error color', (tester) async {
      // Narrow, where a long refusal is likeliest to overflow.
      await pumpDialog(
        tester,
        size: narrowViewport,
        error: 'Nope.',
        brightness: brightness,
      );

      expect(tester.takeException(), isNull);
      expect(
        tester.widget<Text>(find.text('Nope.')).style?.color,
        tokens.error,
      );
    });
  }
}
