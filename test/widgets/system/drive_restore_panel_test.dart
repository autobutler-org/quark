import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/drive_restore_status_controller.dart';
import 'package:quark/models/drive_restore.dart';
import 'package:quark/widgets/system/drive_restore_panel.dart';

/// Storage settings on a restored Quark (#5393): the result of the copy, and
/// the Backup Key behind the admin's password.
void main() {
  Future<void> pump(
    WidgetTester tester,
    DriveRestoreStatusController controller, {
    bool isAdmin = true,
  }) async {
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: DriveRestorePanel(isAdmin: isAdmin, controller: controller),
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
        dismiss: () async => dismissed = true,
      ),
    );

    expect(find.text('12 files came back from Backup A.'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('drive_restore_status_dismiss')),
    );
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
}
