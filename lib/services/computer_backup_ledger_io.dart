import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quark/services/computer_backup_ledger.dart';

/// A record kept as one JSON object per line in [file].
///
/// Append-only: recording a file costs one short write however many there
/// are, and a line cut short by the app being killed is skipped on the next
/// read rather than spoiling the rest. A line lost to a power cut costs
/// little: the Quark recognizes the file when it is offered again.
///
/// Files that change every day leave old lines behind, so [open] writes the
/// file again without them once they outnumber the ones that count (#5575).
class FileComputerBackupLedger extends ComputerBackupLedger {
  FileComputerBackupLedger._(this.file);

  /// Reads the record at [file], empty when the file does not exist yet.
  static Future<FileComputerBackupLedger> open(File file) async {
    final ledger = FileComputerBackupLedger._(file);
    if (!await file.exists()) return ledger;
    final lines = file
        .openRead()
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter());
    var read = 0;
    await for (final line in lines) {
      read++;
      try {
        final decoded = jsonDecode(line);
        if (decoded is Map<String, dynamic>) ledger.apply(decoded);
      } on FormatException {
        // A line the app was killed halfway through writing.
        continue;
      }
    }
    final needed = ledger.lines.length;
    if (read > 2 * needed + _spareLines) await ledger._rewriteFile();
    return ledger;
  }

  /// How many old lines are always left alone.
  static const int _spareLines = 1000;

  /// Writes the record to a file beside it and puts that in its place, so
  /// being cut off leaves one or the other whole.
  Future<void> _rewriteFile() async {
    final fresh = File('${file.path}.new');
    try {
      final sink = fresh.openWrite();
      for (final line in lines) {
        sink.write('\n${jsonEncode(line)}');
      }
      await sink.flush();
      await sink.close();
      await fresh.rename(file.path);
    } on FileSystemException catch (e) {
      debugPrint('[computer_backup_ledger_io.dart] Not rewritten: $e');
    }
  }

  /// Where the record is kept.
  final File file;

  /// The last write, so lines never interleave.
  Future<void> _writes = Future<void>.value();

  @override
  Future<void> persist(Map<String, dynamic> line) {
    // The newline comes first, so a line cut short never swallows the next.
    final write = _writes.then(
      (_) => file.writeAsString('\n${jsonEncode(line)}', mode: FileMode.append),
    );
    // A write that failed must not fail every write after it.
    _writes = write.then<void>((_) {}, onError: (Object _) {});
    return write;
  }
}

/// Desktop: the record's file for [accountKey] in the app's support
/// directory, or one in memory when the platform gives no directory.
Future<ComputerBackupLedger> openComputerBackupLedgerPlatform(
  String accountKey,
) async {
  try {
    final base = await getApplicationSupportDirectory();
    final folder = Directory('${base.path}/computer_backup');
    await folder.create(recursive: true);
    return await FileComputerBackupLedger.open(
      File('${folder.path}/$accountKey.jsonl'),
    );
  } catch (e) {
    debugPrint('[computer_backup_ledger_io.dart] No record file: $e');
    return ComputerBackupLedger();
  }
}
