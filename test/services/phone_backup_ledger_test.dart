import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/services/phone_backup_ledger_io.dart';

/// The phone backup ledger file (#4162), with the failures and runs the
/// Phone backup screen reads (#4166).
void main() {
  late Directory dir;
  late File file;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('phone_backup_ledger_test');
    file = File('${dir.path}/ledger.jsonl');
  });

  tearDown(() => dir.delete(recursive: true));

  PhoneBackupLedgerEntry entry(String id, {DateTime? created}) =>
      PhoneBackupLedgerEntry(
        assetId: id,
        part: PhoneBackupFile.mainPart,
        modified: DateTime(2024, 1, 1),
        size: 10,
        sha256: 'sha-$id',
        path: 'Phone backup/$id.jpg',
        created: created,
      );

  PhoneBackupFailure failure(String id) => PhoneBackupFailure(
    assetId: id,
    reason: PhoneBackupFailureReason.mismatch,
    at: DateTime(2026, 12, 2, 9),
    name: '$id.jpg',
  );

  test('reads back entries, failures and runs', () async {
    final ledger = await FilePhoneBackupLedger.open(file);
    await ledger.record(entry('a', created: DateTime(2025, 6, 1)));
    await ledger.record(entry('b', created: DateTime(2026, 1, 2)));
    await ledger.recordFailure(failure('c'));
    await ledger.recordRun(
      PhoneBackupRun(
        at: DateTime(2026, 12, 1),
        finished: true,
        total: 3,
        backedUp: 2,
      ),
    );
    await ledger.recordRun(
      PhoneBackupRun(at: DateTime(2026, 12, 2), finished: false, total: 3),
    );

    final reopened = await FilePhoneBackupLedger.open(file);

    expect(reopened.entry('a', PhoneBackupFile.mainPart)?.sha256, 'sha-a');
    expect(reopened.newestCapture, DateTime(2026, 1, 2));
    final failed = reopened.failures.single;
    expect(failed.assetId, 'c');
    expect(failed.name, 'c.jpg');
    expect(failed.reason, PhoneBackupFailureReason.mismatch);
    expect(reopened.lastRun?.at, DateTime(2026, 12, 2));
    expect(reopened.lastRun?.finished, isFalse);
    expect(reopened.lastFinishedAt, DateTime(2026, 12, 1));
    expect(reopened.entries, hasLength(2), reason: 'failures are not entries');
  });

  test('a later entry clears its asset\'s failure', () async {
    final ledger = await FilePhoneBackupLedger.open(file);
    await ledger.recordFailure(failure('a'));
    await ledger.record(entry('a'));
    expect(ledger.failures, isEmpty);

    final reopened = await FilePhoneBackupLedger.open(file);

    expect(reopened.failures, isEmpty);
  });

  test('an entry written before capture dates were kept still reads', () async {
    await file.writeAsString(
      '{"id":"a","part":"","modified":1,"size":10,"sha256":"x","path":""}\n'
      '{"kind":"failure","id":\n',
    );

    final ledger = await FilePhoneBackupLedger.open(file);

    expect(ledger.entry('a', PhoneBackupFile.mainPart), isNotNull);
    expect(ledger.newestCapture, isNull);
    expect(ledger.failures, isEmpty, reason: 'a line cut short is skipped');
  });
}
