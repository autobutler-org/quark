import 'package:quark/models/phone_calendar_sync_ledger.dart';
import 'package:quark/services/phone_calendar_ledger_store_stub.dart'
    if (dart.library.io) 'package:quark/services/phone_calendar_ledger_store_io.dart';

/// Persistent per-`(normalizedHost, accountKey)` store for
/// [PhoneCalendarSyncLedger] (#4890, #5484).
///
/// Each host and account gets an isolated ledger record so multiple saved
/// Quarks or household accounts on one device never collide.
abstract interface class PhoneCalendarLedgerStore {
  /// The default platform store (atomic files in Application Support on native
  /// platforms, in-memory fallback on web).
  static PhoneCalendarLedgerStore get platform =>
      createPlatformPhoneCalendarLedgerStore();

  /// Reads the ledger for `(host, accountKey)`, returning an empty disabled
  /// ledger scoped to `(host, accountKey)` when none exists yet.
  Future<PhoneCalendarSyncLedger> read({
    required String host,
    required String accountKey,
  });

  /// Atomically persists [ledger] under its `(normalizedHost, accountKey)`
  /// scope.
  Future<void> write(PhoneCalendarSyncLedger ledger);

  /// Completely removes the ledger for `(host, accountKey)` without affecting
  /// any other host or account.
  Future<void> wipe({required String host, required String accountKey});

  /// Completely removes every ledger stored under [host], across all accounts.
  Future<void> wipeHost(String host);

  /// Lists every stored ledger currently on this device.
  Future<List<PhoneCalendarSyncLedger>> listAll();
}

/// Pure in-memory [PhoneCalendarLedgerStore] used on platforms without disk
/// access and in unit tests (#5484).
class InMemoryPhoneCalendarLedgerStore implements PhoneCalendarLedgerStore {
  final Map<String, Map<String, dynamic>> _rawByStorageId = {};

  @override
  Future<PhoneCalendarSyncLedger> read({
    required String host,
    required String accountKey,
  }) async {
    final normalizedHost = normalizePhoneCalendarHost(host);
    final normalizedAccount = normalizePhoneCalendarAccountKey(accountKey);
    final id = phoneCalendarScopeStorageId(
      host: normalizedHost,
      accountKey: normalizedAccount,
    );
    final raw = _rawByStorageId[id];
    if (raw == null) {
      return PhoneCalendarSyncLedger(
        host: normalizedHost,
        accountKey: normalizedAccount,
      );
    }
    final parsed = PhoneCalendarSyncLedger.fromJson(raw);
    if (parsed.normalizedHost != normalizedHost ||
        parsed.accountKey != normalizedAccount) {
      return PhoneCalendarSyncLedger(
        host: normalizedHost,
        accountKey: normalizedAccount,
      );
    }
    return parsed;
  }

  @override
  Future<void> write(PhoneCalendarSyncLedger ledger) async {
    _rawByStorageId[ledger.storageId] = Map<String, dynamic>.from(
      ledger.toJson(),
    );
  }

  @override
  Future<void> wipe({required String host, required String accountKey}) async {
    _rawByStorageId.remove(
      phoneCalendarScopeStorageId(host: host, accountKey: accountKey),
    );
  }

  @override
  Future<void> wipeHost(String host) async {
    final targetHost = normalizePhoneCalendarHost(host);
    _rawByStorageId.removeWhere((_, raw) {
      final storedHost = raw['normalizedHost'];
      return storedHost is String &&
          normalizePhoneCalendarHost(storedHost) == targetHost;
    });
  }

  @override
  Future<List<PhoneCalendarSyncLedger>> listAll() async => [
    for (final raw in _rawByStorageId.values)
      PhoneCalendarSyncLedger.fromJson(raw),
  ];
}
