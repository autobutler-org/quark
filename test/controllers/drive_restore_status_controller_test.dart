import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/drive_restore_status_controller.dart';
import 'package:quark/models/drive_restore.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What a restored Quark knows about its restore, and the Backup Key an
/// admin reads back (#5393).
void main() {
  test('a Quark that was set up new has no restore', () async {
    final controller = DriveRestoreStatusController(
      status: () async => const DriveRestoreStatus(restored: false),
    );
    addTearDown(controller.dispose);

    await controller.load();

    expect(controller.restore, isNull);
    expect(controller.copying, isFalse);
  });

  test('retries an interrupted copy and dismisses a finished one', () async {
    var phase = DriveRestorePhase.interrupted;
    final calls = <String>[];
    final controller = DriveRestoreStatusController(
      status: () async =>
          DriveRestoreStatus(restored: true, phase: phase, jobId: '7'),
      retryJob: (id) async {
        calls.add('retry $id');
        phase = DriveRestorePhase.copying;
      },
      dismiss: () async {
        calls.add('dismiss');
        return const DriveRestoreStatus(restored: false);
      },
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.restore?.phase, DriveRestorePhase.interrupted);

    await controller.retry();
    expect(calls, ['retry 7']);
    expect(controller.copying, isTrue);

    await controller.dismiss();
    expect(calls, ['retry 7', 'dismiss']);
    expect(controller.restore, isNull);
  });

  test('a retry the Quark refuses keeps the restore and the error', () async {
    final controller = DriveRestoreStatusController(
      status: () async => const DriveRestoreStatus(
        restored: true,
        phase: DriveRestorePhase.interrupted,
        jobId: '7',
      ),
      retryJob: (id) async => throw const ApiException(409),
    );
    addTearDown(controller.dispose);
    await controller.load();

    await controller.retry();

    expect(controller.error, isA<ApiException>());
    expect(controller.restore?.phase, DriveRestorePhase.interrupted);
  });

  test('the Backup Key is held only until it is forgotten', () async {
    Object? refusal = const ApiException(403);
    final controller = DriveRestoreStatusController(
      status: () async => const DriveRestoreStatus(restored: false),
      backupKey: ({required String password}) async {
        if (refusal != null) throw refusal;
        return ['abandon', 'ability'];
      },
    );
    addTearDown(controller.dispose);

    await controller.revealKey('wrong');
    expect(controller.keyWords, isNull);
    expect(Errors.backupKey(controller.keyError), contains('password'));

    refusal = null;
    await controller.revealKey('right');
    expect(controller.keyWords, ['abandon', 'ability']);
    expect(controller.keyError, isNull);

    controller.forgetKey();
    expect(controller.keyWords, isNull);
  });

  test(
    'Backup Key confirmation rejects wrong words and records when right',
    () async {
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
      var confirmed = 0;
      final controller = DriveRestoreStatusController(
        status: () async => const DriveRestoreStatus(restored: false),
        backupKey: ({required String password}) async => words,
        confirmBackupKey: () async => confirmed++,
        pickCheckIndexes: (_) => const [2, 7, 13],
      );
      addTearDown(controller.dispose);

      await controller.revealKey('right');
      expect(controller.checkIndexes, [2, 7, 13]);
      expect(controller.confirmingKey, isFalse);

      controller.startConfirmingKey();
      expect(controller.confirmingKey, isTrue);

      final wrong = await controller.confirmKeyWords([
        'able',
        'wrong',
        'accuse',
      ]);
      expect(wrong, isFalse);
      expect(confirmed, 0);
      expect(controller.checkError, contains('Word 8 does not match'));

      controller.backToWords();
      expect(controller.confirmingKey, isFalse);
      expect(controller.checkError, isNull);

      controller.startConfirmingKey();
      final right = await controller.confirmKeyWords([
        'able',
        'abstract',
        'accuse',
      ]);
      expect(right, isTrue);
      expect(confirmed, 1);
      expect(controller.checkError, isNull);
    },
  );

  test(
    'post-restore checklist toggles, dismisses while incomplete, and reopens',
    () async {
      final doneItems = <String>{};
      var dismissed = false;
      DriveRestoreStatus snapshot() => DriveRestoreStatus(
        restored: !dismissed,
        phase: DriveRestorePhase.done,
        driveName: 'Backup A',
        filesRestored: 10,
        checklistDone: doneItems.toList(),
        checklistDismissed: dismissed && doneItems.length < 4,
      );

      final controller = DriveRestoreStatusController(
        status: () async => snapshot(),
        setChecklistItem: ({required String item, required bool done}) async {
          if (done) {
            doneItems.add(item);
          } else {
            doneItems.remove(item);
          }
          return snapshot();
        },
        dismiss: () async {
          dismissed = true;
          return snapshot();
        },
        reopen: () async {
          dismissed = false;
          return snapshot();
        },
      );
      addTearDown(controller.dispose);

      await controller.load();
      expect(controller.completedSteps, isEmpty);
      expect(controller.remainingChecklistCount, 4);

      await controller.toggleStep(DriveRestoreChecklistStep.backups);
      expect(controller.completedSteps, {DriveRestoreChecklistStep.backups});
      expect(controller.remainingChecklistCount, 3);

      await controller.dismiss();
      expect(controller.restore, isNull);
      expect(controller.checklistDismissed, isTrue);

      await controller.reopen();
      expect(controller.restore, isNotNull);
      expect(controller.checklistDismissed, isFalse);
      expect(controller.completedSteps, {DriveRestoreChecklistStep.backups});
    },
  );
}
