import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/computer_backup.dart';
import 'package:quark/services/computer_backup_ledger_io.dart';

/// The computer's record of what the Quark holds (#5574), read back from its
/// file.
void main() {
  late Directory folder;
  late File file;

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('computer_backup_ledger');
    file = File('${folder.path}/record.jsonl');
  });
  tearDown(() => folder.delete(recursive: true));

  Future<FileComputerBackupLedger> open() =>
      FileComputerBackupLedger.open(file);

  ComputerBackupEntry entry(
    String path, {
    String serial = '',
    String root = 'Computer backup/Laptop',
  }) => ComputerBackupEntry(
    folder: '/docs',
    relativePath: path,
    size: 3,
    modified: 1700000000123456,
    sha256: 'sha-$path',
    quarkPath: '$root/docs/$path',
    serial: serial,
  );

  test('keeps every field, and the last line for a file wins', () async {
    final ledger = await open();
    await ledger.record(entry('a\nb.txt', serial: 'USB1'));
    await ledger.record(
      entry('a\nb.txt', serial: 'USB1').copyWith(dated: true),
    );

    final read = await open();
    expect(read.all, hasLength(1));
    final kept = read.entry('/docs', 'a\nb.txt')!;
    expect(kept.toJson(), {
      ...entry('a\nb.txt', serial: 'USB1').toJson(),
      'dated': true,
    });
  });

  test('follows a move and a renamed computer', () async {
    final ledger = await open();
    await ledger.record(entry('a.txt'));
    await ledger.record(entry('far.txt', serial: 'USB1'));
    await ledger.recordMove(
      entry('a.txt'),
      entry('a.txt').copyWith(
        relativePath: 'b.txt',
        quarkPath: 'Computer backup/Laptop/docs/b.txt',
      ),
    );
    await ledger.recordFolderMove(
      'Computer backup/Laptop',
      'Computer backup/Den',
      serial: '',
    );

    final read = await open();
    expect(read.entry('/docs', 'a.txt'), isNull);
    expect(
      read.entry('/docs', 'b.txt')!.quarkPath,
      'Computer backup/Den/docs/b.txt',
    );
    expect(
      read.entry('/docs', 'far.txt')!.quarkPath,
      'Computer backup/Laptop/docs/far.txt',
    );
  });

  test('forgets one device', () async {
    final ledger = await open();
    await ledger.record(entry('a.txt'));
    await ledger.record(entry('b.txt', serial: 'USB1'));
    await ledger.forget('');

    expect((await open()).all.map((e) => e.relativePath), ['b.txt']);
  });

  test('keeps how the last run went', () async {
    final ledger = await open();
    await ledger.recordRun(
      ComputerBackupRun(
        at: DateTime(2026, 12, 26, 9),
        finished: true,
        total: 5,
        backedUp: 4,
        counts: const {
          ComputerBackupSkip.tooLarge: 1,
          ComputerBackupSkip.link: 3,
        },
        listed: const [
          ComputerBackupSkipped(
            path: '/docs/big.iso',
            reason: ComputerBackupSkip.tooLarge,
          ),
        ],
      ),
    );

    final run = (await open()).lastRun!;
    expect(run.at, DateTime(2026, 12, 26, 9));
    expect((run.finished, run.total, run.backedUp), (true, 5, 4));
    expect(run.notCopied, 1, reason: 'links are passed over on purpose');
    expect(run.listed.single.path, '/docs/big.iso');
  });

  test('a line cut short by a crash costs that line only', () async {
    final ledger = await open();
    await ledger.record(entry('a.txt'));
    await file.writeAsString('\n{"folder":"/docs","pa', mode: FileMode.append);
    final after = await open();
    await after.record(entry('b.txt'));

    expect((await open()).all.map((e) => e.relativePath), ['a.txt', 'b.txt']);
  });
}
