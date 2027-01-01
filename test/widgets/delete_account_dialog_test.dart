import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/settings/delete_account_dialog.dart';

import '../support/tap_target_guidelines.dart'
    show narrowViewport, setViewport, wideViewport;

/// #1762: App Store Review Guideline 5.1.1(v) needs deletion initiated in the
/// app, and a destructive action needs friction in front of it. These pin the
/// friction — the account's password (#2346) — and the two things the dialog must not
/// do: reach anything but the account, or stay quiet about the files it leaves
/// behind for whoever sets the Quark up next.
void main() {
  final passwordField = find.byKey(
    const ValueKey('delete_account_password_field'),
  );
  final filesWarning = find.byKey(
    const ValueKey('delete_account_files_warning'),
  );
  final submit = find.byKey(const ValueKey('delete_account_submit'));
  final cancel = find.byKey(const ValueKey('delete_account_cancel'));

  /// Pumps the dialog at [size] and returns the confirmations it emits.
  Future<List<String>> pumpDialog(
    WidgetTester tester, {
    Size size = wideViewport,
    String? username = 'ada',
    List<String>? events,
  }) async {
    setViewport(tester, size);

    final confirmations = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DeleteAccountDialog(
            username: username,
            onConfirm: confirmations.add,
            onCancel: () => events?.add('cancel'),
          ),
        ),
      ),
    );
    await tester.pump();
    return confirmations;
  }

  for (final (label, size) in [
    ('narrow', narrowViewport),
    ('wide', wideViewport),
  ]) {
    testWidgets('names the account it is about to delete ($label)', (
      tester,
    ) async {
      await pumpDialog(tester, size: size);

      expect(
        find.textContaining('Deletes ada and signs you out everywhere.'),
        findsOneWidget,
      );
      expect(find.text('Delete my account'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('offers nothing that reaches the appliance', (tester) async {
    await pumpDialog(tester);

    // Deleting an account and resetting a Quark are two intents. There is no
    // control here that can turn the first into the second.
    expect(find.byType(Checkbox), findsNothing);
    expect(find.byType(Switch), findsNothing);
  });

  testWidgets('does not confirm until a password is typed (#2346)', (
    tester,
  ) async {
    final confirmations = await pumpDialog(tester);

    expect(find.text('Enter your password to confirm.'), findsOneWidget);
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    await tester.tap(submit);
    await tester.pump();

    expect(confirmations, isEmpty);
  });

  testWidgets('sends the typed password', (tester) async {
    final confirmations = await pumpDialog(tester);

    await tester.enterText(passwordField, 'hunter2hunter2');
    await tester.pump();
    await tester.tap(submit);
    await tester.pump();

    expect(confirmations, ['hunter2hunter2']);
  });

  testWidgets('warns that the files outlive the account', (tester) async {
    await pumpDialog(tester);

    expect(filesWarning, findsOneWidget);
    expect(find.text(kDeleteAccountFilesWarning), findsOneWidget);
    expect(
      kDeleteAccountFilesWarning,
      contains('Whoever sets it up next will be able to open them.'),
    );
    // Naming the remedy, since this dialog deliberately cannot apply it.
    expect(kDeleteAccountFilesWarning, contains('Reset this Quark'));
  });

  testWidgets('says the Quark returns to setup when this is the last account', (
    tester,
  ) async {
    await pumpDialog(tester, size: narrowViewport);

    expect(find.textContaining('this Quark returns to setup'), findsOneWidget);
  });

  testWidgets('still asks for the password when no username is known', (
    tester,
  ) async {
    final confirmations = await pumpDialog(
      tester,
      size: narrowViewport,
      username: null,
    );

    expect(
      find.textContaining('Deletes your account and signs you out everywhere.'),
      findsOneWidget,
    );
    await tester.enterText(passwordField, 'hunter2hunter2');
    await tester.pump();
    await tester.tap(submit);
    await tester.pump();

    expect(confirmations, ['hunter2hunter2']);
  });

  testWidgets('cancels without confirming', (tester) async {
    final events = <String>[];
    final confirmations = await pumpDialog(
      tester,
      size: narrowViewport,
      events: events,
    );

    await tester.tap(cancel);
    await tester.pump();

    expect(events, ['cancel']);
    expect(confirmations, isEmpty);
  });
}
