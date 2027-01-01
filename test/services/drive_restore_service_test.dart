import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/drive_restore.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/drive_restore_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// What the app sends a Quark with no account to restore it from a backup
/// drive (#5393), and how it reads the answers and the refusals.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  const summary = {
    'serial': 'USB1',
    'driveName': 'Backup A',
    'run': '2026-11-02 09.00',
    'backupAt': '2026-11-02T09:00:00Z',
    'runs': [
      {'run': '2026-11-02 09.00', 'completedAt': '2026-11-02T09:00:00Z'},
    ],
    'accounts': 2,
    'admins': ['ada'],
    'folders': [
      {
        'folder': 'Built-in storage',
        'name': 'Built-in storage',
        'serial': '',
        'sizeBytes': 2048,
        'attached': true,
        'target': 'same-drive',
      },
      {
        'folder': 'Photos (USB 90C82C65)',
        'name': 'Photos',
        'serial': '90C82C65',
        'sizeBytes': 4096,
        'attached': false,
        'target': 'left-out',
      },
    ],
    'restoreBytes': 2048,
  };

  test('lists the backup drives with no session', () async {
    answer(200, {
      'drives': [
        {
          'serial': 'USB1',
          'name': 'Backup A',
          'kind': 'restorable',
          'lastBackupAt': '2026-11-02T09:00:00Z',
        },
        {'serial': 'USB2', 'name': 'Old', 'kind': 'no-backup-key'},
        {'serial': 'USB3', 'name': 'Older', 'kind': 'legacy'},
      ],
    });

    final drives = await DriveRestoreService.listDrives();

    expect(drives.map((d) => d.kind), [
      DriveRestoreDriveKind.restorable,
      DriveRestoreDriveKind.noBackupKey,
      DriveRestoreDriveKind.legacy,
    ]);
    expect(drives.first.lastBackupAt, isNotNull);
    expect(drives[1].lastBackupAt, isNull);
    final request = requests.single;
    expect(request.method, 'GET');
    expect(request.url.path, '$apiBasePath/setup/backup-drives');
    expect(request.headers.containsKey('Authorization'), isFalse);
  });

  test('inspect sends the drive, the key and missingToBuiltIn, and reads the '
      'summary', () async {
    answer(200, summary);

    final got = await DriveRestoreService.inspect(
      serial: 'USB1',
      backupKey: 'abandon ability',
      missingToBuiltIn: true,
    );

    expect(got.driveName, 'Backup A');
    expect(got.accounts, 2);
    expect(got.admins, ['ada']);
    expect(got.restoreBytes, 2048);
    expect(got.hasMissingDrives, isTrue);
    expect(got.folders.last.name, 'Photos');
    final request = requests.single;
    expect(request.url.path, '$apiBasePath/setup/backup-drives/inspect');
    expect(jsonDecode(request.body), {
      'serial': 'USB1',
      'backupKey': 'abandon ability',
      'missingToBuiltIn': true,
    });
    expect(request.headers.containsKey('Authorization'), isFalse);

    answer(200, summary);
    await DriveRestoreService.inspect(
      serial: 'USB1',
      backupKey: 'abandon ability',
      missingToBuiltIn: false,
      run: '2026-11-01 09.00',
    );
    expect(jsonDecode(requests.last.body), {
      'serial': 'USB1',
      'backupKey': 'abandon ability',
      'run': '2026-11-01 09.00',
      'missingToBuiltIn': false,
    });
  });

  test('restore sends the choices and reads what was restored', () async {
    answer(202, {'jobId': '7', 'summary': summary});

    final got = await DriveRestoreService.restore(
      serial: 'USB1',
      backupKey: 'abandon ability',
      missingToBuiltIn: true,
      run: '2026-11-01 09.00',
    );

    expect(got.run, '2026-11-02 09.00');
    final request = requests.single;
    expect(request.url.path, '$apiBasePath/setup/backup-drives/restore');
    expect(jsonDecode(request.body), {
      'serial': 'USB1',
      'backupKey': 'abandon ability',
      'run': '2026-11-01 09.00',
      'missingToBuiltIn': true,
    });
  });

  test('a refusal carries its code and what the Quark sent with it', () async {
    answer(422, {
      'code': 'backup_unreadable',
      'error': 'The newest backup is damaged.',
      'earlierRuns': [
        {'run': '2026-11-01 09.00', 'completedAt': '2026-11-01T09:00:00Z'},
      ],
    });

    await expectLater(
      DriveRestoreService.inspect(
        serial: 'USB1',
        backupKey: 'x',
        missingToBuiltIn: true,
      ),
      throwsA(
        isA<DriveRestoreRefusedException>()
            .having((e) => e.code, 'code', 'backup_unreadable')
            .having((e) => e.earlierRuns, 'earlierRuns', ['2026-11-01 09.00'])
            .having(
              (e) => e.serverMessage,
              'serverMessage',
              'The newest backup is damaged.',
            ),
      ),
    );

    answer(409, {
      'code': 'backup_from_newer_version',
      'error': 'newer',
      'requiredQuarkVersion': '2.4.0',
    });
    await expectLater(
      DriveRestoreService.restore(
        serial: 'USB1',
        backupKey: 'x',
        missingToBuiltIn: false,
      ),
      throwsA(
        isA<DriveRestoreRefusedException>().having(
          (e) => e.requiredQuarkVersion,
          'requiredQuarkVersion',
          '2.4.0',
        ),
      ),
    );
  });

  test('a failure with no code is an ordinary API error', () async {
    answer(500);

    await expectLater(
      DriveRestoreService.listDrives(),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 500)),
    );
  });

  test('reads the state of the restore this Quark came back from', () async {
    answer(200, {
      'restored': true,
      'phase': 'interrupted',
      'driveName': 'Backup A',
      'progress': 0.25,
      'jobId': '7',
      'filesRestored': 0,
      'leftOut': ['Photos'],
    });

    final status = await DriveRestoreService.status();

    expect(status.restored, isTrue);
    expect(status.phase, DriveRestorePhase.interrupted);
    expect(status.progress, 0.25);
    expect(status.jobId, '7');
    expect(status.leftOut, ['Photos']);
    expect(requests.single.url.path, '$apiBasePath/storage/drive-restore');
  });
}
