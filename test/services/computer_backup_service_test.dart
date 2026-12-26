import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/computer_backup_report.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/computer_backup_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// One entry of the list as the Quark answers it.
Map<String, dynamic> _entry([Map<String, dynamic> changes = const {}]) => {
  'id': 'laptop-5579',
  'name': 'Study desktop',
  'state': 'failed',
  'backupEnabled': true,
  'targetSerial': 'USB-1',
  'targetDriveOnline': true,
  'filesTotal': 1220,
  'filesBackedUp': 1200,
  'filesLeft': 12,
  'filesFailed': 3,
  'filesDeletedOnQuark': 5,
  'skipped': {'tooLarge': 2, 'aNewReason': 1},
  'folders': 3,
  'foldersMissing': 0,
  'foldersUnreadable': 1,
  'lastFinishedAt': '2026-12-26T11:00:00Z',
  'reportedAt': '2026-12-26T12:00:00Z',
  ...changes,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useFakeQuark();

  test('list reads each computer and what it last reported', () async {
    answer(200, {
      'computers': [_entry()],
    });

    final computer = (await ComputerBackupService.list()).single;

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/computer-backups');
    expect(computer.id, 'laptop-5579');
    expect(computer.state, ComputerBackupState.failed);
    expect(computer.filesTotal, 1220);
    expect(computer.targetDriveOnline, isTrue);
    expect(computer.reportedAt, DateTime.utc(2026, 12, 26, 12));
    final report = computer.report;
    expect(report.name, 'Study desktop');
    expect(report.backupEnabled, isTrue);
    expect(report.targetSerial, 'USB-1');
    expect(report.filesBackedUp, 1200);
    expect(report.filesLeft, 12);
    expect(report.filesFailed, 3);
    expect(report.filesDeletedOnQuark, 5);
    expect(report.skipped, {
      ComputerBackupSkipReason.tooLarge: 2,
      'aNewReason': 1,
    });
    expect(report.folders, 3);
    expect(report.foldersMissing, 0);
    expect(report.foldersUnreadable, 1);
    expect(report.lastFinishedAt, DateTime.utc(2026, 12, 26, 11));
  });

  test('every state is read, and one this app does not know is never up to '
      'date', () async {
    final known = ComputerBackupState.values.where(
      (s) => s != ComputerBackupState.unknown,
    );
    answer(200, {
      'computers': [
        for (final state in known) _entry({'state': state.wireValue}),
        _entry({'state': 'somethingNew'}),
      ],
    });

    final states = [
      for (final c in await ComputerBackupService.list()) c.state,
    ];

    expect(states, [...known, ComputerBackupState.unknown]);
  });

  test('a computer that never finished a run has no finish date', () async {
    answer(200, {
      'computers': [_entry()..remove('lastFinishedAt')],
    });
    final computer = (await ComputerBackupService.list()).single;
    expect(computer.report.lastFinishedAt, isNull);
  });

  test('a missing count is an error, not zero', () async {
    answer(200, {
      'computers': [_entry()..remove('filesLeft')],
    });
    await expectLater(ComputerBackupService.list(), throwsFormatException);
  });

  test('report sends the counts for the computer it names', () async {
    answer(204, '');

    await ComputerBackupService.report(
      'laptop-5579',
      ComputerBackupReport(
        name: 'Study desktop',
        backupEnabled: true,
        filesBackedUp: 1200,
        filesLeft: 0,
        filesFailed: 3,
        filesDeletedOnQuark: 5,
        skipped: const {ComputerBackupSkipReason.links: 7},
        folders: 2,
        foldersMissing: 1,
        foldersUnreadable: 0,
        lastFinishedAt: DateTime.utc(2026, 12, 26, 11),
      ),
    );

    expect(requests.single.method, 'PUT');
    expect(
      requests.single.url.path,
      '$apiBasePath/computer-backups/laptop-5579',
    );
    expect(jsonDecode(requests.single.body), {
      'name': 'Study desktop',
      'backupEnabled': true,
      'targetSerial': '',
      'filesBackedUp': 1200,
      'filesLeft': 0,
      'filesFailed': 3,
      'filesDeletedOnQuark': 5,
      'skipped': {'links': 7},
      'folders': 2,
      'foldersMissing': 1,
      'foldersUnreadable': 0,
      'lastFinishedAt': '2026-12-26T11:00:00.000Z',
    });
  });

  test('remove deletes the computer it names', () async {
    answer(204, '');
    await ComputerBackupService.remove('laptop-5579');
    expect(requests.single.method, 'DELETE');
    expect(
      requests.single.url.path,
      '$apiBasePath/computer-backups/laptop-5579',
    );
  });

  test('a refusal throws its status', () async {
    answer(404, {'error': 'no such computer'});
    await expectLater(
      ComputerBackupService.remove('laptop-5579'),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 404)),
    );
  });
}
