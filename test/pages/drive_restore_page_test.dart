import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/drive_restore_controller.dart';
import 'package:quark/models/drive_restore.dart';
import 'package:quark/pages/drive_restore_page.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/recovery_phrase.dart';

import '../support/pump.dart';

/// The restore wizard from the first screen to sign-in (#5393): the Backup
/// Key, what comes back, the restore, and the refusals in plain words.
void main() {
  final wholeKey = recoveryWords.take(recoveryPhraseWords).join(' ');
  DriveRestoreSummary summaryFor({required bool missingToBuiltIn}) =>
      DriveRestoreSummary(
        driveName: 'Backup A',
        run: '2026-11-02 09.00',
        backupAt: null,
        accounts: 2,
        admins: const ['ada'],
        folders: const [
          DriveRestoreFolder(
            name: 'Built-in storage',
            sizeBytes: 2048,
            attached: true,
          ),
          DriveRestoreFolder(name: 'Photos', sizeBytes: 4096, attached: false),
        ],
        restoreBytes: missingToBuiltIn ? 6144 : 2048,
      );

  late List<String> calls;
  Object? inspectError;
  Object? inspectWithMissingError;

  Future<GoRouter> pump(
    WidgetTester tester, {
    List<DriveRestoreDrive> drives = const [
      DriveRestoreDrive(
        serial: 'USB1',
        name: 'Backup A',
        kind: DriveRestoreDriveKind.restorable,
      ),
    ],
  }) async {
    final controller = DriveRestoreController(
      listDrives: () async => drives,
      inspect:
          ({
            required String serial,
            required String backupKey,
            required bool missingToBuiltIn,
            String? run,
          }) async {
            calls.add('inspect $serial $missingToBuiltIn');
            if (inspectError != null) throw inspectError!;
            if (missingToBuiltIn && inspectWithMissingError != null) {
              throw inspectWithMissingError!;
            }
            return summaryFor(missingToBuiltIn: missingToBuiltIn);
          },
      restore:
          ({
            required String serial,
            required String backupKey,
            required bool missingToBuiltIn,
            String? run,
          }) async {
            calls.add('restore $serial $missingToBuiltIn');
            return summaryFor(missingToBuiltIn: missingToBuiltIn);
          },
    );
    addTearDown(controller.dispose);
    return pumpRouted(
      tester,
      size: const Size(700, 1600),
      initialLocation: AppRoutes.driveRestore,
      routes: [
        GoRoute(
          path: AppRoutes.driveRestore,
          builder: (context, state) => DriveRestorePage(controller: controller),
        ),
        GoRoute(
          path: AppRoutes.setup,
          builder: (context, state) => const Text('setup page'),
        ),
        GoRoute(
          path: AppRoutes.login,
          builder: (context, state) => Text(
            'login restored=${state.uri.queryParameters[AppRoutes.loginRestoredParam]}',
          ),
        ),
      ],
    );
  }

  setUp(() {
    calls = [];
    inspectError = null;
    inspectWithMissingError = null;
  });

  testWidgets('the key opens the drive, the restore runs, and sign-in takes '
      'over', (tester) async {
    await pump(tester);

    expect(find.text('Enter your Backup Key'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('drive_restore_key_field')),
      'abandon ability',
    );
    await tester.pump();
    expect(find.text('2 of 16 words'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('drive_restore_key_submit')));
    await tester.pump();
    expect(calls, isEmpty, reason: 'two words are not a key');

    await tester.enterText(
      find.byKey(const ValueKey('drive_restore_key_field')),
      wholeKey,
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('drive_restore_key_submit')));
    await tester.pumpAndSettle();

    expect(calls, ['inspect USB1 true']);
    expect(find.text('This is what comes back'), findsOneWidget);
    expect(
      find.textContaining('holds 2 accounts and 6.0 KB of files'),
      findsOneWidget,
    );
    expect(find.text('Photos (not plugged in)'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('drive_restore_confirm_missing_switch')),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('holds 2 accounts and 2.0 KB of files'),
      findsOneWidget,
    );
    expect(calls, ['inspect USB1 true', 'inspect USB1 false']);

    await tester.tap(
      find.byKey(const ValueKey('drive_restore_confirm_restore')),
    );
    await tester.pumpAndSettle();

    expect(calls.last, 'restore USB1 false');
    expect(find.text('login restored=1'), findsOneWidget);
  });

  testWidgets('shows free-space warning before restore when missing drives do '
      'not fit, and clears it when toggled off', (tester) async {
    inspectWithMissingError = const DriveRestoreRefusedException(
      'not_enough_space',
      neededBytes: 6144,
      freeBytes: 3072,
    );
    await pump(tester);

    await tester.enterText(
      find.byKey(const ValueKey('drive_restore_key_field')),
      wholeKey,
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('drive_restore_key_submit')));
    await tester.pumpAndSettle();

    expect(find.text('This is what comes back'), findsOneWidget);
    expect(
      find.textContaining('holds 2 accounts and 6.0 KB of files'),
      findsOneWidget,
    );
    expect(
      find.textContaining('they need 6.0 KB and 3.0 KB is free'),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('drive_restore_confirm_missing_switch')),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining('holds 2 accounts and 2.0 KB of files'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('drive_restore_confirm_error')),
      findsNothing,
    );
  });

  testWidgets('a wrong key says so in plain words and restores nothing', (
    tester,
  ) async {
    inspectError = const DriveRestoreRefusedException('wrong_backup_key');
    await pump(tester);

    await tester.enterText(
      find.byKey(const ValueKey('drive_restore_key_field')),
      wholeKey,
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('drive_restore_key_submit')));
    await tester.pumpAndSettle();

    expect(find.textContaining('do not open this drive'), findsOneWidget);
    expect(find.textContaining('wrong_backup_key'), findsNothing);
    expect(find.text('This is what comes back'), findsNothing);
    expect(calls, ['inspect USB1 true']);
  });

  testWidgets('a damaged newest backup offers the earlier one', (tester) async {
    inspectError = const DriveRestoreRefusedException(
      'backup_unreadable',
      earlierRuns: ['2026-11-01 09.00'],
    );
    await pump(tester);

    await tester.enterText(
      find.byKey(const ValueKey('drive_restore_key_field')),
      wholeKey,
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('drive_restore_key_submit')));
    await tester.pumpAndSettle();
    expect(find.textContaining('is damaged'), findsOneWidget);

    inspectError = null;
    await tester.tap(
      find.byKey(const ValueKey('drive_restore_key_earlier_2026-11-01 09.00')),
    );
    await tester.pumpAndSettle();

    expect(find.text('This is what comes back'), findsOneWidget);
  });

  testWidgets('with no drive plugged in it says so and goes back to setup', (
    tester,
  ) async {
    await pump(tester, drives: const []);

    expect(find.text(Errors.driveRestoreNoDrive), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('drive_restore_set_up_new')));
    await tester.pumpAndSettle();

    expect(find.text('setup page'), findsOneWidget);
  });

  testWidgets('setting up as new leaves the wizard', (tester) async {
    await pump(tester);

    await tester.tap(find.byKey(const ValueKey('drive_restore_key_cancel')));
    await tester.pumpAndSettle();

    expect(find.text('setup page'), findsOneWidget);
    expect(calls, isEmpty);
  });
}
