import 'package:quark/models/phone_backup.dart';
import 'package:quark/services/phone_backup_ledger_stub.dart'
    if (dart.library.io) 'package:quark/services/phone_backup_ledger_io.dart'
    as platform;

/// The phone's record of which library files the Quark holds (#4162), for
/// one Quark and one account.
///
/// A run skips whatever is here, so an entry is written only once the Quark
/// has accepted the upload with a matching hash, or has said it already
/// knows the hash. Nothing is ever removed: an edited asset gets a newer
/// entry in place of the old one.
abstract class PhoneBackupLedger {
  /// The entry for [part] of the asset [assetId], or null when that file has
  /// never been backed up.
  PhoneBackupLedgerEntry? entry(String assetId, String part);

  /// Every entry, one per asset and part.
  Iterable<PhoneBackupLedgerEntry> get all;

  /// Keeps [entry], replacing the one for the same asset and part.
  Future<void> record(PhoneBackupLedgerEntry entry);
}

/// What a ledger says about a whole asset.
extension PhoneBackupLedgerAssets on PhoneBackupLedger {
  /// The entries for every file of [asset] as it is now, main file first, or
  /// null when the ledger misses one. An asset edited on the phone has a
  /// newer modification date than its entries, so it is not held.
  List<PhoneBackupLedgerEntry>? holding(PhoneBackupAsset asset) {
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
}

/// A ledger that lives only as long as the app does: what a platform with no
/// disk gets, and a ready-made fake for tests.
class InMemoryPhoneBackupLedger implements PhoneBackupLedger {
  /// Every entry, keyed by asset id and part.
  final Map<(String, String), PhoneBackupLedgerEntry> entries = {};

  @override
  PhoneBackupLedgerEntry? entry(String assetId, String part) =>
      entries[(assetId, part)];

  @override
  Iterable<PhoneBackupLedgerEntry> get all => entries.values;

  @override
  Future<void> record(PhoneBackupLedgerEntry entry) async {
    entries[(entry.assetId, entry.part)] = entry;
  }
}

/// Opens the ledger filed under [accountKey], which names one Quark and one
/// account. On iOS and Android it is a file in the app's own support
/// directory; elsewhere it is in memory.
Future<PhoneBackupLedger> openPhoneBackupLedger(String accountKey) =>
    platform.openPhoneBackupLedgerPlatform(accountKey);
