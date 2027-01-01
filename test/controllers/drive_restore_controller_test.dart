import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/drive_restore_controller.dart';
import 'package:quark/models/drive_restore.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/recovery_phrase.dart';

/// The restore wizard's steps (#5393): the Quark is asked nothing until the
/// key is whole, nothing is restored before the confirmation, and a refusal
/// leaves the wizard where it can be tried again.
void main() {
  final wholeKey = recoveryWords.take(recoveryPhraseWords).join(' ');
  const drive = DriveRestoreDrive(
    serial: 'USB1',
    name: 'Backup A',
    kind: DriveRestoreDriveKind.restorable,
  );
  const summaryWithoutMissing = DriveRestoreSummary(
    driveName: 'Backup A',
    run: '2026-11-02 09.00',
    backupAt: null,
    accounts: 2,
    admins: ['ada'],
    folders: [
      DriveRestoreFolder(
        name: 'Built-in storage',
        sizeBytes: 2048,
        attached: true,
      ),
      DriveRestoreFolder(name: 'Photos', sizeBytes: 4096, attached: false),
    ],
    restoreBytes: 2048,
  );
  const summaryWithMissing = DriveRestoreSummary(
    driveName: 'Backup A',
    run: '2026-11-02 09.00',
    backupAt: null,
    accounts: 2,
    admins: ['ada'],
    folders: [
      DriveRestoreFolder(
        name: 'Built-in storage',
        sizeBytes: 2048,
        attached: true,
      ),
      DriveRestoreFolder(name: 'Photos', sizeBytes: 4096, attached: false),
    ],
    restoreBytes: 6144,
  );

  late List<String> calls;
  Object? inspectError;
  Object? inspectWithMissingError;
  Object? restoreError;

  DriveRestoreController build({
    List<DriveRestoreDrive> drives = const [drive],
  }) {
    final controller = DriveRestoreController(
      listDrives: () async => drives,
      inspect:
          ({
            required String serial,
            required String backupKey,
            required bool missingToBuiltIn,
            String? run,
          }) async {
            calls.add(
              'inspect $serial ${run ?? 'newest'} $missingToBuiltIn $backupKey',
            );
            if (inspectError != null) throw inspectError!;
            if (missingToBuiltIn && inspectWithMissingError != null) {
              throw inspectWithMissingError!;
            }
            return missingToBuiltIn
                ? summaryWithMissing
                : summaryWithoutMissing;
          },
      restore:
          ({
            required String serial,
            required String backupKey,
            required bool missingToBuiltIn,
            String? run,
          }) async {
            calls.add('restore $serial ${run ?? 'newest'} $missingToBuiltIn');
            if (restoreError != null) throw restoreError!;
            return missingToBuiltIn
                ? summaryWithMissing
                : summaryWithoutMissing;
          },
    );
    addTearDown(controller.dispose);
    return controller;
  }

  setUp(() {
    calls = [];
    inspectError = null;
    inspectWithMissingError = null;
    restoreError = null;
  });

  test('picks the first drive that can restore', () async {
    final controller = build(
      drives: const [
        DriveRestoreDrive(
          serial: 'OLD',
          name: 'Old',
          kind: DriveRestoreDriveKind.legacy,
        ),
        drive,
      ],
    );
    expect(controller.drivesLoaded, isFalse);

    await controller.loadDrives();

    expect(controller.drivesLoaded, isTrue);
    expect(controller.drive?.serial, 'USB1');
    controller.choose('OLD');
    expect(controller.drive?.serial, 'OLD');
  });

  test('a Quark that is already set up offers no drive', () async {
    final controller = DriveRestoreController(
      listDrives: () async =>
          throw const DriveRestoreRefusedException('already_set_up'),
    );
    addTearDown(controller.dispose);

    await controller.loadDrives();

    expect(controller.drivesLoaded, isTrue);
    expect(controller.drive, isNull);
  });

  test('an incomplete key never reaches the Quark', () async {
    final controller = build();
    await controller.loadDrives();

    controller.typeKey('abandon  Ability\n zzzz');
    expect(controller.key.words, ['abandon', 'ability', 'zzzz']);
    expect(controller.key.unknownWords, ['zzzz']);
    await controller.checkKey();

    expect(calls, isEmpty);
    expect(controller.step, DriveRestoreStep.key);
  });

  test('a whole key is checked, confirmed and restored', () async {
    final controller = build();
    await controller.loadDrives();
    controller.typeKey('  ${wholeKey.toUpperCase()}  ');

    await controller.checkKey();
    expect(controller.step, DriveRestoreStep.confirm);
    expect(controller.summary?.accounts, 2);
    expect(controller.summary?.restoreBytes, 6144);
    expect(calls, ['inspect USB1 newest true $wholeKey']);

    controller.setMissingToBuiltIn(false);
    final restoring = controller.restore();
    expect(controller.step, DriveRestoreStep.restoring);
    await restoring;

    expect(controller.step, DriveRestoreStep.restored);
    expect(calls.last, 'restore USB1 newest false');
    expect(controller.key.words, isEmpty, reason: 'the key is forgotten');
  });

  test('toggling missingToBuiltIn re-inspects and updates size and space '
      'checks', () async {
    final controller = build();
    await controller.loadDrives();
    controller.typeKey(wholeKey);

    await controller.checkKey();
    expect(controller.step, DriveRestoreStep.confirm);
    expect(controller.summary?.restoreBytes, 6144);
    expect(controller.error, isNull);

    await controller.setMissingToBuiltIn(false);
    expect(controller.missingToBuiltIn, isFalse);
    expect(controller.summary?.restoreBytes, 2048);
    expect(controller.error, isNull);
    expect(calls.last, 'inspect USB1 newest false $wholeKey');

    inspectWithMissingError = const DriveRestoreRefusedException(
      'not_enough_space',
      neededBytes: 6144,
      freeBytes: 3072,
    );
    await controller.setMissingToBuiltIn(true);
    expect(controller.missingToBuiltIn, isTrue);
    expect(controller.summary?.restoreBytes, 6144);
    expect(
      controller.error,
      isA<DriveRestoreRefusedException>().having(
        (e) => e.code,
        'code',
        'not_enough_space',
      ),
    );
    expect(calls.last, 'inspect USB1 newest true $wholeKey');

    await controller.setMissingToBuiltIn(false);
    expect(controller.summary?.restoreBytes, 2048);
    expect(controller.error, isNull);
  });

  test('when missing drives exceed built-in free space on initial check, '
      'confirm shows the space warning and toggling off clears it', () async {
    inspectWithMissingError = const DriveRestoreRefusedException(
      'not_enough_space',
      neededBytes: 6144,
      freeBytes: 3072,
    );
    final controller = build();
    await controller.loadDrives();
    controller.typeKey(wholeKey);

    await controller.checkKey();
    expect(controller.step, DriveRestoreStep.confirm);
    expect(controller.missingToBuiltIn, isTrue);
    expect(controller.summary?.restoreBytes, 6144);
    expect(
      controller.error,
      isA<DriveRestoreRefusedException>().having(
        (e) => e.code,
        'code',
        'not_enough_space',
      ),
    );
    expect(calls, [
      'inspect USB1 newest true $wholeKey',
      'inspect USB1 newest false $wholeKey',
    ]);

    await controller.setMissingToBuiltIn(false);
    expect(controller.summary?.restoreBytes, 2048);
    expect(controller.error, isNull);
  });

  test('when built-in files alone exceed free space, checkKey stays on the '
      'key step with the refusal', () async {
    inspectError = const DriveRestoreRefusedException(
      'not_enough_space',
      neededBytes: 6144,
      freeBytes: 1024,
    );
    final controller = build();
    await controller.loadDrives();
    controller.typeKey(wholeKey);

    await controller.checkKey();
    expect(controller.step, DriveRestoreStep.key);
    expect(controller.summary, isNull);
    expect(
      controller.error,
      isA<DriveRestoreRefusedException>().having(
        (e) => e.code,
        'code',
        'not_enough_space',
      ),
    );
  });

  test('a wrong key stays on the key step with the refusal', () async {
    final controller = build();
    await controller.loadDrives();
    controller.typeKey(wholeKey);
    inspectError = const DriveRestoreRefusedException('wrong_backup_key');

    await controller.checkKey();

    expect(controller.step, DriveRestoreStep.key);
    expect(controller.error, isA<DriveRestoreRefusedException>());
    expect(controller.busy, isFalse);

    controller.typeKey('$wholeKey ');
    expect(controller.error, isNull, reason: 'typing clears the refusal');
  });

  test('an unreadable backup offers the earlier ones, and restores the one '
      'picked', () async {
    final controller = build();
    await controller.loadDrives();
    controller.typeKey(wholeKey);
    inspectError = const DriveRestoreRefusedException(
      'backup_unreadable',
      earlierRuns: ['2026-11-01 09.00'],
    );
    await controller.checkKey();
    expect(controller.earlierRuns, ['2026-11-01 09.00']);

    inspectError = null;
    await controller.checkKey(run: '2026-11-01 09.00');
    await controller.restore();

    expect(calls.last, 'restore USB1 2026-11-01 09.00 true');
  });

  test('a refused restore returns to the confirmation', () async {
    final controller = build();
    await controller.loadDrives();
    controller.typeKey(wholeKey);
    await controller.checkKey();
    restoreError = const DriveRestoreRefusedException('not_enough_space');

    await controller.restore();

    expect(controller.step, DriveRestoreStep.confirm);
    expect(controller.error, isA<DriveRestoreRefusedException>());

    controller.back();
    expect(controller.step, DriveRestoreStep.key);
    expect(controller.error, isNull);
  });
}
