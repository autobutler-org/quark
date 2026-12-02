import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/services/phone_backup_ledger.dart';

/// A ledger kept as one JSON object per line in [file].
///
/// Append-only: recording a file costs one short write however large the
/// library is, and a line cut short by the app being killed is skipped on
/// the next read rather than spoiling the rest. A later line for the same
/// asset and part replaces an earlier one. The whole ledger is held in
/// memory, a couple of hundred bytes per file.
class FilePhoneBackupLedger extends InMemoryPhoneBackupLedger {
  FilePhoneBackupLedger._(this.file);

  /// Reads the ledger at [file], empty when the file does not exist yet.
  static Future<FilePhoneBackupLedger> open(File file) async {
    final ledger = FilePhoneBackupLedger._(file);
    if (!await file.exists()) return ledger;
    final lines = file
        .openRead()
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    await for (final line in lines) {
      try {
        final entry = PhoneBackupLedgerEntry.fromJson(jsonDecode(line));
        if (entry != null) ledger.entries[(entry.assetId, entry.part)] = entry;
      } on FormatException {
        // A line the app was killed halfway through writing.
        continue;
      }
    }
    return ledger;
  }

  /// Where the ledger is kept.
  final File file;

  /// The last write, so lines never interleave.
  Future<void> _writes = Future<void>.value();

  @override
  Future<void> record(PhoneBackupLedgerEntry entry) {
    final write = _writes.then((_) async {
      await file.writeAsString(
        '${jsonEncode(entry.toJson())}\n',
        mode: FileMode.append,
        flush: true,
      );
      await super.record(entry);
    });
    // A write that failed must not fail every write after it.
    _writes = write.then<void>((_) {}, onError: (Object _) {});
    return write;
  }
}

/// iOS, Android and desktop: the ledger file for [accountKey] in the app's
/// support directory, or an in-memory ledger when the platform gives no
/// directory.
Future<PhoneBackupLedger> openPhoneBackupLedgerPlatform(
  String accountKey,
) async {
  try {
    final base = await getApplicationSupportDirectory();
    final folder = Directory('${base.path}/phone_backup');
    await folder.create(recursive: true);
    return await FilePhoneBackupLedger.open(
      File('${folder.path}/$accountKey.jsonl'),
    );
  } catch (e) {
    debugPrint('[phone_backup_ledger_io.dart] No ledger file: $e');
    return InMemoryPhoneBackupLedger();
  }
}
