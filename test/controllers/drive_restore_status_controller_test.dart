import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/drive_restore_status_controller.dart';
import 'package:quark/models/drive_restore.dart';
import 'package:quark/utils/error_text.dart';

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
      dismiss: () async => calls.add('dismiss'),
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
}
