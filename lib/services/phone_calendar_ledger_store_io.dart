import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quark/models/phone_calendar_sync_ledger.dart';
import 'package:quark/services/phone_calendar_ledger_store.dart';

/// Native factory returning a singleton [FilePhoneCalendarLedgerStore] rooted
/// in the app's private Application Support directory (#5484).
PhoneCalendarLedgerStore createPlatformPhoneCalendarLedgerStore() =>
    FilePhoneCalendarLedgerStore.instance;

/// File-backed [PhoneCalendarLedgerStore] storing one JSON file per
/// `(normalizedHost, accountKey)` and updating each atomically via a temporary
/// file write + flush + rename (#5484).
class FilePhoneCalendarLedgerStore implements PhoneCalendarLedgerStore {
  /// Creates a store writing ledger files under the directory returned by
  /// [directoryProvider].
  FilePhoneCalendarLedgerStore({
    Future<Directory> Function()? directoryProvider,
  }) : _directoryProvider = directoryProvider ?? _defaultDirectory;

  /// App-wide singleton store.
  static final FilePhoneCalendarLedgerStore instance =
      FilePhoneCalendarLedgerStore();

  final Future<Directory> Function() _directoryProvider;
  final InMemoryPhoneCalendarLedgerStore _fallback =
      InMemoryPhoneCalendarLedgerStore();

  /// Serializes read/write/wipe operations so concurrent callers never race a
  /// temporary file rename against a wipe.
  Future<void> _queue = Future<void>.value();
  int _tmpCounter = 0;

  static Future<Directory> _defaultDirectory() async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}/phone_calendar_sync');
  }

  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<Directory?> _tryDir({required bool create}) async {
    try {
      final dir = await _directoryProvider();
      if (create && !await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    } catch (e) {
      debugPrint('[phone_calendar_ledger_store_io.dart] Fallback to RAM: $e');
      return null;
    }
  }

  File _fileFor(Directory dir, String storageId) =>
      File('${dir.path}/$storageId.json');

  @override
  Future<PhoneCalendarSyncLedger> read({
    required String host,
    required String accountKey,
  }) => _serialized(() async {
    final normalizedHost = normalizePhoneCalendarHost(host);
    final normalizedAccount = normalizePhoneCalendarAccountKey(accountKey);
    final dir = await _tryDir(create: false);
    if (dir == null) {
      return _fallback.read(
        host: normalizedHost,
        accountKey: normalizedAccount,
      );
    }
    final storageId = phoneCalendarScopeStorageId(
      host: normalizedHost,
      accountKey: normalizedAccount,
    );
    final file = _fileFor(dir, storageId);
    if (!await file.exists()) {
      return PhoneCalendarSyncLedger(
        host: normalizedHost,
        accountKey: normalizedAccount,
      );
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) {
        final parsed = PhoneCalendarSyncLedger.fromJson(decoded);
        if (parsed.normalizedHost == normalizedHost &&
            parsed.accountKey == normalizedAccount) {
          return parsed;
        }
      }
    } catch (e) {
      debugPrint(
        '[phone_calendar_ledger_store_io.dart] Unreadable ledger file: $e',
      );
    }
    return PhoneCalendarSyncLedger(
      host: normalizedHost,
      accountKey: normalizedAccount,
    );
  });

  @override
  Future<void> write(PhoneCalendarSyncLedger ledger) => _serialized(() async {
    final dir = await _tryDir(create: true);
    if (dir == null) {
      await _fallback.write(ledger);
      return;
    }
    final target = _fileFor(dir, ledger.storageId);
    final nonce = ++_tmpCounter;
    final tmp = File('${target.path}.$nonce.tmp');
    try {
      await tmp.writeAsString(jsonEncode(ledger.toJson()), flush: true);
      await tmp.rename(target.path);
    } catch (_) {
      if (await tmp.exists()) {
        try {
          await tmp.delete();
        } catch (_) {}
      }
      rethrow;
    }
  });

  @override
  Future<void> wipe({required String host, required String accountKey}) =>
      _serialized(() async {
        final dir = await _tryDir(create: false);
        if (dir == null) {
          await _fallback.wipe(host: host, accountKey: accountKey);
          return;
        }
        final storageId = phoneCalendarScopeStorageId(
          host: host,
          accountKey: accountKey,
        );
        final file = _fileFor(dir, storageId);
        if (await file.exists()) {
          await file.delete();
        }
      });

  @override
  Future<void> wipeHost(String host) => _serialized(() async {
    final targetHost = normalizePhoneCalendarHost(host);
    final dir = await _tryDir(create: false);
    if (dir == null) {
      await _fallback.wipeHost(targetHost);
      return;
    }
    if (!await dir.exists()) return;
    await for (final entity in dir.list()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final decoded = jsonDecode(await entity.readAsString());
        if (decoded is Map<String, dynamic>) {
          final storedHost = decoded['normalizedHost'];
          if (storedHost is String &&
              normalizePhoneCalendarHost(storedHost) == targetHost) {
            await entity.delete();
          }
        }
      } catch (_) {
        // Ignore unrelated or corrupt file during host sweep.
      }
    }
  });

  @override
  Future<List<PhoneCalendarSyncLedger>> listAll() => _serialized(() async {
    final dir = await _tryDir(create: false);
    if (dir == null) return _fallback.listAll();
    if (!await dir.exists()) return const [];
    final results = <PhoneCalendarSyncLedger>[];
    await for (final entity in dir.list()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final decoded = jsonDecode(await entity.readAsString());
        if (decoded is Map<String, dynamic>) {
          results.add(PhoneCalendarSyncLedger.fromJson(decoded));
        }
      } catch (_) {
        continue;
      }
    }
    return results;
  });
}
