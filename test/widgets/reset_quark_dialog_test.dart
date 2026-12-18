import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/settings/reset_quark_dialog.dart';

import '../support/tap_target_guidelines.dart'
    show narrowViewport, setViewport, wideViewport;

/// #1762: the appliance-wide wipe is a different intent from deleting an
/// account, so it is a different dialog. What it defaults to is the whole
/// argument for splitting them — everything on the Quark, nothing on a drive
/// that merely happens to be plugged in — and the warning only speaks once the
/// user has turned something off and left data behind.
void main() {
  final passwordField = find.byKey(
    const ValueKey('reset_quark_password_field'),
  );
  final database = find.byKey(const ValueKey('reset_quark_database'));
  final files = find.byKey(const ValueKey('reset_quark_files'));
  final devices = find.byKey(const ValueKey('reset_quark_devices'));
  final warning = find.byKey(const ValueKey('reset_quark_warning'));
  final driveWarning = find.byKey(
    const ValueKey('reset_quark_devices_warning'),
  );
  final scope = find.byKey(const ValueKey('reset_quark_scope'));
  final submit = find.byKey(const ValueKey('reset_quark_submit'));

  bool isChecked(WidgetTester tester, Finder tile) =>
      tester.widget<CheckboxListTile>(tile).value ?? false;

  /// Taps [target], scrolling it into view first.
  ///
  /// The dialog scrolls its own content on a narrow viewport, so a checkbox
  /// below the fold is there but not hittable until it has been scrolled to.
  Future<void> tapVisible(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await tester.pump();
  }

  /// Pumps the dialog at [size] and returns the confirmations it emits.
  Future<List<(QuarkResetSelection, String)>> pumpDialog(
    WidgetTester tester, {
    Size size = wideViewport,
  }) async {
    setViewport(tester, size);

    final confirmations = <(QuarkResetSelection, String)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ResetQuarkDialog(
            onConfirm: (selection, typed) =>
                confirmations.add((selection, typed)),
            onCancel: () {},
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
    testWidgets('selects the whole appliance but no attached drive ($label)', (
      tester,
    ) async {
      await pumpDialog(tester, size: size);

      expect(isChecked(tester, database), isTrue);
      expect(isChecked(tester, files), isTrue);
      // Reaching a drive plugged in for unrelated reasons stays a deliberate act.
      expect(isChecked(tester, devices), isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('stays quiet while nothing would be left behind', (tester) async {
    await pumpDialog(tester);

    expect(warning, findsNothing);
  });

  testWidgets('warns once stored files are left out', (tester) async {
    await pumpDialog(tester);

    await tapVisible(tester, files);

    expect(warning, findsOneWidget);
    expect(find.text(kResetQuarkPartialWarning), findsOneWidget);
  });

  // #2052: the drive checkbox reaches outside the appliance and warns on opt-in.
  testWidgets('stays quiet about drives until one is included', (tester) async {
    await pumpDialog(tester);

    expect(driveWarning, findsNothing);
  });

  testWidgets('warns louder once an attached drive is included', (
    tester,
  ) async {
    await pumpDialog(tester);

    await tapVisible(tester, devices);

    expect(driveWarning, findsOneWidget);
    expect(find.text(kResetQuarkDriveWarning), findsOneWidget);
  });

  testWidgets('drops the drive warning when the drive is unchecked again', (
    tester,
  ) async {
    await pumpDialog(tester, size: narrowViewport);

    await tapVisible(tester, devices);
    await tapVisible(tester, devices);

    expect(driveWarning, findsNothing);
  });

  // #2052: the dialog summarizes what the current selection keeps.
  testWidgets('says what the selection keeps', (tester) async {
    await pumpDialog(tester);

    expect(scope, findsOneWidget);
    expect(find.textContaining('Keeps'), findsOneWidget);
  });

  testWidgets('warns once the accounts are left out', (tester) async {
    await pumpDialog(tester, size: narrowViewport);

    await tapVisible(tester, database);

    expect(warning, findsOneWidget);
    // Keeping the database is not a return to setup, so the warning must not
    // tell the admin that the next person can reach what was left (#3774).
    expect(find.text(kResetQuarkAccountsStayWarning), findsOneWidget);
    expect(find.text(kResetQuarkPartialWarning), findsNothing);
  });

  // #3774: the database box is the only one that drops accounts.
  testWidgets('says accounts go only while accounts and settings is checked', (
    tester,
  ) async {
    await pumpDialog(tester, size: narrowViewport);

    expect(find.text(kResetQuarkDropsAccountsIntro), findsOneWidget);
    expect(find.textContaining('Every account on it goes'), findsOneWidget);

    await tapVisible(tester, database);

    expect(find.text(kResetQuarkDropsAccountsIntro), findsNothing);
    expect(find.textContaining('Every account on it goes'), findsNothing);
    expect(find.text(kResetQuarkKeepsAccountsIntro), findsOneWidget);

    await tapVisible(tester, database);

    expect(find.text(kResetQuarkDropsAccountsIntro), findsOneWidget);
    expect(find.text(kResetQuarkKeepsAccountsIntro), findsNothing);
  });

  testWidgets('goes quiet again once everything is back on', (tester) async {
    await pumpDialog(tester, size: narrowViewport);

    await tapVisible(tester, files);
    await tapVisible(tester, files);

    expect(warning, findsNothing);
  });

  // #2346: the password gates the reset.
  testWidgets('does not reset until a password is typed', (tester) async {
    final confirmations = await pumpDialog(tester);

    expect(find.text('Enter your password to confirm.'), findsOneWidget);
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    await tapVisible(tester, submit);

    expect(confirmations, isEmpty);
  });

  testWidgets('confirms the selection with the typed password', (tester) async {
    final confirmations = await pumpDialog(tester);

    await tapVisible(tester, devices);
    await tester.enterText(passwordField, 'hunter2hunter2');
    await tester.pump();
    await tapVisible(tester, submit);

    expect(confirmations.single.$2, 'hunter2hunter2');
    final selection = confirmations.single.$1;
    expect(selection.database, isTrue);
    expect(selection.files, isTrue);
    expect(selection.devices, isTrue);
  });

  testWidgets('refuses to send a reset that would do nothing', (tester) async {
    final confirmations = await pumpDialog(tester, size: narrowViewport);

    await tester.enterText(passwordField, 'hunter2hunter2');
    await tester.pump();
    await tapVisible(tester, database);
    await tapVisible(tester, files);

    // The Quark answers 400 to a request that selects nothing. Not sending it
    // is how the user finds that out.
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    await tapVisible(tester, submit);

    expect(confirmations, isEmpty);
  });
}
