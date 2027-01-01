import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/drive_restore_status_controller.dart';
import 'package:quark/models/drive_restore.dart';
import 'package:quark/widgets/system/drive_restore_panel.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Storage settings on a restored Quark (#5393): the result of the copy, and
/// the Backup Key behind the admin's password.
void main() {
  Future<void> pump(
    WidgetTester tester,
    DriveRestoreStatusController controller, {
    bool isAdmin = true,
    bool? backupKeyConfirmed,
    VoidCallback? onBackupKeyConfirmed,
    VoidCallback? onOpenBackups,
    VoidCallback? onOpenPeople,
    VoidCallback? onOpenNetwork,
  }) async {
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: DriveRestorePanel(
              isAdmin: isAdmin,
              controller: controller,
              backupKeyConfirmed: backupKeyConfirmed,
              onBackupKeyConfirmed: onBackupKeyConfirmed,
              onOpenBackups: onOpenBackups,
              onOpenPeople: onOpenPeople,
              onOpenNetwork: onOpenNetwork,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('a finished restore gives its result and can be dismissed', (
    tester,
  ) async {
    var dismissed = false;
    await pump(
      tester,
      DriveRestoreStatusController(
        status: () async => const DriveRestoreStatus(
          restored: true,
          phase: DriveRestorePhase.done,
          driveName: 'Backup A',
          progress: 1,
          filesRestored: 12,
        ),
        dismiss: () async {
          dismissed = true;
          return const DriveRestoreStatus(restored: false);
        },
      ),
    );

    expect(find.text('12 files came back from Backup A.'), findsOneWidget);
    final dismissButton = find.byKey(
      const ValueKey('drive_restore_status_dismiss'),
    );
    await tester.ensureVisible(dismissButton);
    await tester.tap(dismissButton);
    await tester.pump();

    expect(dismissed, isTrue);
    expect(
      find.byKey(const ValueKey('drive_restore_status_banner')),
      findsNothing,
    );
  });

  testWidgets('someone who is not an admin sees the copy and no actions', (
    tester,
  ) async {
    await pump(
      tester,
      DriveRestoreStatusController(
        status: () async => const DriveRestoreStatus(
          restored: true,
          phase: DriveRestorePhase.interrupted,
          driveName: 'Backup A',
          jobId: '7',
        ),
      ),
      isAdmin: false,
    );

    expect(find.text('Copying your files stopped'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('drive_restore_status_retry')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('drive_restore_backup_key_tile')),
      findsNothing,
    );
  });

  testWidgets('the Backup Key shows after the password and is then forgotten', (
    tester,
  ) async {
    final passwords = <String>[];
    final controller = DriveRestoreStatusController(
      status: () async => const DriveRestoreStatus(restored: false),
      backupKey: ({required String password}) async {
        passwords.add(password);
        return ['abandon', 'ability'];
      },
    );
    await pump(tester, controller);

    expect(
      find.byKey(const ValueKey('drive_restore_status_banner')),
      findsNothing,
    );
    await tester.tap(
      find.byKey(const ValueKey('drive_restore_backup_key_tile')),
    );
    await tester.pumpAndSettle();
    expect(find.text('1. abandon'), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('drive_restore_reveal_password')),
      'hunter2',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('drive_restore_reveal_submit')));
    await tester.pumpAndSettle();

    expect(passwords, ['hunter2']);
    expect(find.text('1. abandon'), findsOneWidget);
    expect(find.text('2. ability'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('drive_restore_reveal_close')));
    await tester.pumpAndSettle();
    expect(controller.keyWords, isNull);
  });

  testWidgets(
    'post-restore checklist links, ticks, dismisses to reopen card, and reopens',
    (tester) async {
      final opened = <String>[];
      final doneItems = <String>{};
      var dismissed = false;
      DriveRestoreStatus current() => DriveRestoreStatus(
        restored: !dismissed,
        phase: DriveRestorePhase.done,
        driveName: 'Backup A',
        progress: 1,
        filesRestored: 12,
        checklistDone: doneItems.toList(),
        checklistDismissed: dismissed && doneItems.length < 4,
      );

      final controller = DriveRestoreStatusController(
        status: () async => current(),
        dismiss: () async {
          dismissed = true;
          return current();
        },
        reopen: () async {
          dismissed = false;
          return current();
        },
        setChecklistItem: ({required String item, required bool done}) async {
          if (done) {
            doneItems.add(item);
          } else {
            doneItems.remove(item);
          }
          return current();
        },
      );
      await pump(
        tester,
        controller,
        onOpenBackups: () => opened.add('backups'),
        onOpenPeople: () => opened.add('people'),
        onOpenNetwork: () => opened.add('network'),
      );

      await tester.tap(
        find.byKey(const ValueKey('drive_restore_checklist_check_backups')),
      );
      await tester.pumpAndSettle();
      expect(doneItems, {'backups'});

      await tester.tap(
        find.byKey(const ValueKey('drive_restore_checklist_open_backups')),
      );
      await tester.tap(
        find.byKey(const ValueKey('drive_restore_checklist_open_sign_in')),
      );
      await tester.tap(
        find.byKey(
          const ValueKey('drive_restore_checklist_open_remote_access'),
        ),
      );
      expect(opened, ['backups', 'people', 'network']);

      final dismissButton = find.byKey(
        const ValueKey('drive_restore_status_dismiss'),
      );
      await tester.ensureVisible(dismissButton);
      await tester.tap(dismissButton);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('drive_restore_status_banner')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('drive_restore_checklist_reopen')),
        findsOneWidget,
      );
      expect(find.text('3 of 4 steps left'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('drive_restore_checklist_reopen')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('drive_restore_status_banner')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'unconfirmed Backup Key requires sampled-word check before closing',
    (tester) async {
      const words = [
        'abandon',
        'ability',
        'able',
        'about',
        'above',
        'absent',
        'absorb',
        'abstract',
        'absurd',
        'abuse',
        'access',
        'accident',
        'account',
        'accuse',
        'achieve',
        'acid',
      ];
      var confirmedCalls = 0;
      var onConfirmedCalls = 0;
      final controller = DriveRestoreStatusController(
        status: () async => const DriveRestoreStatus(restored: false),
        backupKey: ({required String password}) async => words,
        confirmBackupKey: () async => confirmedCalls++,
        pickCheckIndexes: (_) => const [0, 5, 15],
      );
      await pump(
        tester,
        controller,
        backupKeyConfirmed: false,
        onBackupKeyConfirmed: () => onConfirmedCalls++,
      );

      await tester.tap(
        find.byKey(const ValueKey('drive_restore_backup_key_tile')),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('drive_restore_reveal_password')),
        'pw',
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('drive_restore_reveal_submit')),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('drive_restore_reveal_continue')),
      );
      await tester.pumpAndSettle();

      // Wrong word keeps dialog open and does not confirm.
      await tester.enterText(
        find.byKey(const ValueKey('drive_restore_reveal_check_1')),
        'abandon',
      );
      await tester.enterText(
        find.byKey(const ValueKey('drive_restore_reveal_check_6')),
        'wrong',
      );
      await tester.enterText(
        find.byKey(const ValueKey('drive_restore_reveal_check_16')),
        'acid',
      );
      await tester.tap(
        find.byKey(const ValueKey('drive_restore_reveal_confirm')),
      );
      await tester.pumpAndSettle();

      expect(confirmedCalls, 0);
      expect(find.textContaining('Word 6 does not match'), findsOneWidget);

      // Correct words confirm and close dialog.
      await tester.enterText(
        find.byKey(const ValueKey('drive_restore_reveal_check_6')),
        'absent',
      );
      await tester.tap(
        find.byKey(const ValueKey('drive_restore_reveal_confirm')),
      );
      await tester.pumpAndSettle();

      expect(confirmedCalls, 1);
      expect(onConfirmedCalls, 1);
      expect(find.byType(DriveRestoreKeyReveal), findsNothing);
    },
  );
}
