import 'package:flutter/foundation.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/services/phone_backup_ledger_stub.dart'
    if (dart.library.io) 'package:quark/services/phone_backup_ledger_io.dart'
    as platform;

/// The phone's record of which library files the Quark holds (#4162), for
/// one Quark and one account, and of how backup has gone (#4166): the files
/// the last attempt could not back up and how the last run ended.
///
/// A run skips whatever is already recorded, so an entry is written only once
/// the Quark has accepted the upload with a matching hash, or has said it
/// already knows the hash. Nothing is ever deleted: an edited asset gets a
/// newer entry in place of the old one, a held entry clears its asset's failure,
/// and a file later deleted on the Quark is marked `removedOnQuark` so
/// automatic runs do not undo the user's Quark deletion while status and
/// freeing space reflect it (#4736).
abstract class PhoneBackupLedger {
  /// The entry for [part] of the asset [assetId], or null when that file has
  /// never been backed up.
  PhoneBackupLedgerEntry? entry(String assetId, String part);

  /// Every entry, one per asset and part.
  Iterable<PhoneBackupLedgerEntry> get all;

  /// Keeps [entry], replacing the one for the same asset and part, and
  /// clears the asset's failure.
  Future<void> record(PhoneBackupLedgerEntry entry);

  /// The assets the last attempt at each could not back up.
  Iterable<PhoneBackupFailure> get failures;

  /// Keeps [failure], replacing any earlier one for the same asset.
  Future<void> recordFailure(PhoneBackupFailure failure);

  /// How the last run through the whole library ended, null before one has.
  PhoneBackupRun? get lastRun;

  /// When a run last got through the whole library, null before one has.
  DateTime? get lastFinishedAt;

  /// Keeps [run] as the last one.
  Future<void> recordRun(PhoneBackupRun run);

  /// The newest capture date among the photos the Quark holds, null before
  /// any entry carries one.
  DateTime? get newestCapture;
}

/// What a ledger says about a whole asset.
extension PhoneBackupLedgerAssets on PhoneBackupLedger {
  /// The entries for every file of [asset] as it is now, main file first, or
  /// null when the ledger misses one. Includes entries marked
  /// [PhoneBackupLedgerEntry.removedOnQuark] so automatic backup runs do not
  /// re-upload files the user deleted on the Quark (#4736).
  List<PhoneBackupLedgerEntry>? recorded(PhoneBackupAsset asset) {
    final entries = [
      for (final part in [
        PhoneBackupFile.mainPart,
        if (asset.isLivePhoto) PhoneBackupFile.livePart,
      ])
        entry(asset.id, part),
    ];
    return entries.every((e) => e?.modified == asset.modified)
        ? entries.nonNulls.toList()
        : null;
  }

  /// The entries for every file of [asset] still held on the Quark now, main
  /// file first, or null when the ledger misses one or any part is marked
  /// removed on the Quark (#4736). An asset edited on the phone has a newer
  /// modification date than its entries, so it is not held.
  List<PhoneBackupLedgerEntry>? holding(PhoneBackupAsset asset) {
    final entries = recorded(asset);
    if (entries == null || entries.any((e) => e.removedOnQuark)) return null;
    return entries;
  }
}

/// A ledger that lives only as long as the app does: what a platform with no
/// disk gets, and a ready-made fake for tests.
///
/// A subclass that keeps the ledger somewhere overrides [persist], and reads
/// back what it kept through [apply].
class InMemoryPhoneBackupLedger implements PhoneBackupLedger {
  /// Every entry, keyed by asset id and part.
  final Map<(String, String), PhoneBackupLedgerEntry> entries = {};

  /// Every failure, keyed by asset id.
  final Map<String, PhoneBackupFailure> failuresById = {};

  PhoneBackupRun? _lastRun;
  DateTime? _lastFinishedAt;
  DateTime? _newestCapture;
  bool _newestCaptureDirty = false;

  @override
  PhoneBackupLedgerEntry? entry(String assetId, String part) =>
      entries[(assetId, part)];

  @override
  Iterable<PhoneBackupLedgerEntry> get all => entries.values;

  @override
  Iterable<PhoneBackupFailure> get failures => failuresById.values;

  @override
  PhoneBackupRun? get lastRun => _lastRun;

  @override
  DateTime? get lastFinishedAt => _lastFinishedAt;

  @override
  DateTime? get newestCapture {
    if (_newestCaptureDirty) {
      DateTime? newest;
      for (final entry in entries.values) {
        if (entry.removedOnQuark) continue;
        final created = entry.created;
        if (created != null && (newest == null || created.isAfter(newest))) {
          newest = created;
        }
      }
      _newestCapture = newest;
      _newestCaptureDirty = false;
    }
    return _newestCapture;
  }

  @override
  Future<void> record(PhoneBackupLedgerEntry entry) => _keep(entry.toJson());

  @override
  Future<void> recordFailure(PhoneBackupFailure failure) =>
      _keep(failure.toJson());

  @override
  Future<void> recordRun(PhoneBackupRun run) => _keep(run.toJson());

  Future<void> _keep(Map<String, dynamic> line) async {
    await persist(line);
    apply(line);
  }

  /// Stores one line before it takes effect. Nothing, in memory.
  @protected
  Future<void> persist(Map<String, dynamic> line) async {}

  /// Takes one stored line into memory: an entry, a failure or a run. A
  /// line this build cannot read is skipped.
  void apply(Map<String, dynamic> line) {
    switch (line['kind']) {
      case PhoneBackupFailure.kind:
        final failure = PhoneBackupFailure.fromJson(line);
        if (failure != null) failuresById[failure.assetId] = failure;
      case PhoneBackupRun.kind:
        final run = PhoneBackupRun.fromJson(line);
        if (run == null) return;
        _lastRun = run;
        if (run.finished) _lastFinishedAt = run.at;
      default:
        final entry = PhoneBackupLedgerEntry.fromJson(line);
        if (entry == null) return;
        entries[(entry.assetId, entry.part)] = entry;
        if (!entry.removedOnQuark) failuresById.remove(entry.assetId);
        _newestCaptureDirty = true;
    }
  }
}

/// Opens the ledger filed under [accountKey], which names one Quark and one
/// account. On iOS and Android it is a file in the app's own support
/// directory; elsewhere it is in memory.
Future<PhoneBackupLedger> openPhoneBackupLedger(String accountKey) =>
    platform.openPhoneBackupLedgerPlatform(accountKey);
