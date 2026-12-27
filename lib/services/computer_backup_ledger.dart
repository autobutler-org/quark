import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/models/computer_backup.dart';
import 'package:quark/services/computer_backup_ledger_stub.dart'
    if (dart.library.io) 'package:quark/services/computer_backup_ledger_io.dart'
    as platform;

/// The computer's record of which of its files the Quark holds (#5574), for
/// one Quark and one account, and of how the last run went.
///
/// An entry is written only once the Quark has accepted a file with a
/// matching hash. Nothing is dropped because a file is gone from the
/// computer: the copy stays on the Quark, and a file that comes back
/// unchanged is not sent again.
///
/// This class keeps the record for as long as the app runs, which is also
/// what a test uses. A subclass that keeps it somewhere overrides [persist],
/// and reads back what it kept through [apply].
class ComputerBackupLedger {
  /// Every entry, by added folder and then by path inside it.
  final Map<String, Map<String, ComputerBackupEntry>> _folders = {};

  /// One copy of each device serial, which every entry shares.
  final Map<String, String> _serials = {};

  ComputerBackupRun? _lastRun;

  /// The entry for the file at [relativePath] in the added folder [folder],
  /// or null when it was never sent.
  ComputerBackupEntry? entry(String folder, String relativePath) =>
      _folders[folder]?[relativePath];

  /// Every entry.
  Iterable<ComputerBackupEntry> get all =>
      _folders.values.expand((entries) => entries.values);

  /// How the last run ended, null before one has.
  ComputerBackupRun? get lastRun => _lastRun;

  /// Keeps [entry], replacing the one for the same file.
  Future<void> record(ComputerBackupEntry entry) => _keep(entry.toJson());

  /// Keeps [run] as the last one. One that ended just as the last did costs a
  /// short line, since runs that copy a file or two happen all day.
  Future<void> recordRun(ComputerBackupRun run) {
    final last = _lastRun;
    final same =
        last != null &&
        jsonEncode(last.endedAt(run.at).toJson()) == jsonEncode(run.toJson());
    return _keep(
      same
          ? {'kind': _again, 'at': run.at.millisecondsSinceEpoch}
          : run.toJson(),
    );
  }

  /// The shortest list of lines that [apply] turns into this record.
  Iterable<Map<String, dynamic>> get lines sync* {
    for (final entry in all) {
      yield entry.toJson();
    }
    if (_lastRun case final run?) yield run.toJson();
  }

  /// Records that the file [from] tells of is now the one [to] does, on the
  /// computer and on the Quark.
  Future<void> recordMove(ComputerBackupEntry from, ComputerBackupEntry to) =>
      _keep({
        ...to.toJson(),
        'kind': _moved,
        'fromFolder': from.folder,
        'fromPath': from.relativePath,
      });

  /// Forgets [entry], so that its file is sent as a new one.
  Future<void> recordRemoved(ComputerBackupEntry entry) => _keep({
    'kind': _removed,
    'folder': entry.folder,
    'path': entry.relativePath,
  });

  /// Records that the folder [from] on the device [serial] is now [to], with
  /// everything in it, as renaming the computer does.
  Future<void> recordFolderMove(
    String from,
    String to, {
    required String serial,
  }) => _keep({'kind': _folderMoved, 'from': from, 'to': to, 'serial': serial});

  /// Forgets every entry on the device [serial], so everything is sent again.
  Future<void> forget(String serial) =>
      _keep({'kind': _forgotten, 'serial': serial});

  static const _again = 'again';
  static const _moved = 'moved';
  static const _removed = 'removed';
  static const _folderMoved = 'folderMoved';
  static const _forgotten = 'forgotten';

  Future<void> _keep(Map<String, dynamic> line) async {
    await persist(line);
    apply(line);
  }

  /// Stores one line before it takes effect. Nothing, in memory.
  @protected
  Future<void> persist(Map<String, dynamic> line) async {}

  /// Takes one stored line into memory. A line this build cannot read is
  /// skipped.
  void apply(Map<String, dynamic> line) {
    switch (line['kind']) {
      case null:
        _put(ComputerBackupEntry.fromJson(line));
      case ComputerBackupRun.kind:
        _lastRun = ComputerBackupRun.fromJson(line) ?? _lastRun;
      case _again:
        if (line['at'] case final int at) {
          _lastRun = _lastRun?.endedAt(DateTime.fromMillisecondsSinceEpoch(at));
        }
      case _moved:
        _folders[line['fromFolder']]?.remove(line['fromPath']);
        _put(ComputerBackupEntry.fromJson(line));
      case _removed:
        _folders[line['folder']]?.remove(line['path']);
      case _folderMoved:
        final from = line['from'];
        final to = line['to'];
        if (from is! String || to is! String) return;
        String moved(String path) => path.startsWith('$from/')
            ? '$to${path.substring(from.length)}'
            : path;
        _rewrite(
          line['serial'],
          (entry) => entry.copyWith(
            quarkPath: moved(entry.quarkPath),
            copies: [for (final copy in entry.copies) moved(copy)],
          ),
        );
      case _forgotten:
        _rewrite(line['serial'], (_) => null);
    }
  }

  void _put(ComputerBackupEntry? entry) {
    if (entry == null) return;
    // The folder and serial are the same for every file in a folder, so all
    // of its entries hold one string rather than one each.
    final entries = _folders[entry.folder] ??= {};
    final folder = entries.values.firstOrNull?.folder ?? entry.folder;
    entries[entry.relativePath] = entry.copyWith(
      folder: folder,
      serial: _serials.putIfAbsent(entry.serial, () => entry.serial),
    );
  }

  /// Replaces every entry on [serial] with what [change] answers, dropping
  /// it on null.
  void _rewrite(
    Object? serial,
    ComputerBackupEntry? Function(ComputerBackupEntry entry) change,
  ) {
    for (final entries in _folders.values) {
      for (final entry in entries.values.toList()) {
        if (entry.serial != serial) continue;
        final changed = change(entry);
        if (changed == null) {
          entries.remove(entry.relativePath);
        } else {
          entries[entry.relativePath] = changed;
        }
      }
    }
  }
}

/// Opens the record filed under [accountKey], which names one Quark and one
/// account: a file in the app's own support directory, or one in memory
/// where the platform gives no directory.
Future<ComputerBackupLedger> openComputerBackupLedger(String accountKey) =>
    platform.openComputerBackupLedgerPlatform(accountKey);
