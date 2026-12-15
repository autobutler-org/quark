import 'package:flutter/foundation.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/services/phone_backup_library.dart';
import 'package:quark/services/photo_hashes_service.dart';
import 'package:quark/utils/phone_backup_config.dart';

/// Which backed-up items freeing up space offers.
enum PhoneFreeUpScope {
  /// Only items taken more than [PhoneBackupConfig.freeUpMinAge] ago. The
  /// default.
  olderThan30Days,

  /// Everything backed up.
  everything,
}

/// Where freeing up space stands.
enum PhoneFreeUpPhase {
  /// Nothing has been checked yet.
  idle,

  /// Reading the library and the ledger.
  checking,

  /// The candidates are known and waiting for the person to confirm.
  ready,

  /// Asking the Quark once more, then the phone, to delete.
  deleting,

  /// The phone removed [PhoneFreeUpController.freedCount] items.
  freed,

  /// The person said no to the phone's prompt. Nothing was deleted.
  canceled,

  /// The Quark did not confirm holding any of them just now, so the phone
  /// was not asked. Nothing was deleted.
  unconfirmed,

  /// The phone has no trash, so nothing was deleted.
  unsupported,

  /// The check or the deletion failed before the phone was asked. Nothing
  /// was deleted.
  failed,
}

/// One backed-up asset and the ledger entries for its files.
typedef PhoneFreeUpCandidate = ({
  PhoneBackupAsset asset,
  List<PhoneBackupLedgerEntry> entries,
});

/// Frees up space on the phone by deleting photos and videos the Quark
/// already holds (#4168). The only code that deletes anything from the
/// phone.
///
/// A candidate is an asset the backup ledger holds as it is now: every one
/// of its files was accepted by the Quark with a matching SHA-256, and it has
/// not been edited since. Names and dates never match anything.
///
/// [check] reads the library and ledger, then confirms every candidate live
/// against the Quark's `known-hashes` before offering it (#4736). [freeUp]
/// reads the library and ledger again, keeps only what [check] offered, asks
/// the Quark once more whether it still holds every file's hash, and hands the
/// phone only the assets it confirms. The phone then asks the person itself
/// (iOS) or moves them to its trash (Android 11+), so they can be recovered
/// for 30 days. What it removed is reported afterwards; nothing is promised
/// before.
///
/// Every platform and service call is a constructor parameter, so a test
/// passes fakes.
class PhoneFreeUpController extends ChangeNotifier {
  /// Creates a controller. The defaults are the real phone and the real
  /// Quark.
  PhoneFreeUpController({
    Future<Set<String>> Function(List<String> hashes) knownHashes =
        PhotoHashesService.knownHashes,
    Future<List<PhoneBackupAsset>> Function() listAssets =
        PhoneBackupLibrary.list,
    Future<PhoneFreeUpDeletion> Function(List<String> ids) deleteAssets =
        PhoneBackupLibrary.delete,
    Future<PhoneBackupLedger> Function(String accountKey) openLedger =
        openPhoneBackupLedger,
    PhoneBackupAccount? Function() account =
        PhoneBackupController.signedInAccount,
    DateTime Function() now = DateTime.now,
  }) : _knownHashes = knownHashes,
       _listAssets = listAssets,
       _deleteAssets = deleteAssets,
       _openLedger = openLedger,
       _account = account,
       _now = now;

  final Future<Set<String>> Function(List<String> hashes) _knownHashes;
  final Future<List<PhoneBackupAsset>> Function() _listAssets;
  final Future<PhoneFreeUpDeletion> Function(List<String> ids) _deleteAssets;
  final Future<PhoneBackupLedger> Function(String accountKey) _openLedger;
  final PhoneBackupAccount? Function() _account;
  final DateTime Function() _now;

  PhoneFreeUpScope _scope = PhoneFreeUpScope.olderThan30Days;
  bool _includeFavorites = false;
  PhoneFreeUpPhase _phase = PhoneFreeUpPhase.idle;
  Object? _error;
  int _freedCount = 0;
  int _freedBytes = 0;
  bool _disposed = false;

  /// The account [check] read, and every backed-up asset it found.
  String? _checkedKey;
  List<PhoneFreeUpCandidate> _backedUp = const [];

  /// Which backed-up items are offered.
  PhoneFreeUpScope get scope => _scope;

  /// Whether favorites are offered. Off by default.
  bool get includeFavorites => _includeFavorites;

  /// Where freeing up space stands.
  PhoneFreeUpPhase get phase => _phase;

  /// Why the phase is [PhoneFreeUpPhase.failed], for `Errors.message`.
  Object? get error => _error;

  /// Whether a check or a deletion is going.
  bool get isBusy =>
      _phase == PhoneFreeUpPhase.checking ||
      _phase == PhoneFreeUpPhase.deleting;

  /// The backed-up assets the scope and the favorites switch offer.
  List<PhoneFreeUpCandidate> get candidates => [
    for (final candidate in _backedUp)
      if (_offers(candidate.asset)) candidate,
  ];

  /// How many items [candidates] holds.
  int get count => candidates.length;

  /// How much space [candidates] takes, from the sizes the ledger recorded.
  int get bytes => _bytesOf(candidates);

  /// How many items the phone removed, once the phase is
  /// [PhoneFreeUpPhase.freed].
  int get freedCount => _freedCount;

  /// How much space the removed items took.
  int get freedBytes => _freedBytes;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _set(PhoneFreeUpPhase phase, {Object? error}) {
    _phase = phase;
    _error = error;
    if (!_disposed) notifyListeners();
  }

  /// Offers items taken more than 30 days ago, or everything backed up.
  void setScope(PhoneFreeUpScope scope) {
    if (isBusy || scope == _scope) return;
    _scope = scope;
    _set(_readyOr(_phase), error: _checkedKey == null ? _error : null);
  }

  /// Offers favorites too, or leaves them alone.
  void setIncludeFavorites(bool include) {
    if (isBusy || include == _includeFavorites) return;
    _includeFavorites = include;
    _set(_readyOr(_phase), error: _checkedKey == null ? _error : null);
  }

  /// A choice changed after a deletion: back to confirming, with the result
  /// of the last one gone.
  PhoneFreeUpPhase _readyOr(PhoneFreeUpPhase phase) =>
      _checkedKey == null ||
          phase == PhoneFreeUpPhase.idle ||
          phase == PhoneFreeUpPhase.checking
      ? phase
      : PhoneFreeUpPhase.ready;

  /// Finds every asset the ledger holds as it is now on the phone and confirms
  /// live with the Quark that it still holds every file's hash (#4736).
  Future<void> check() async {
    if (isBusy) return;
    final account = _account();
    if (account == null) return _set(PhoneFreeUpPhase.idle);
    _checkedKey = null;
    _set(PhoneFreeUpPhase.checking);
    try {
      final local = await _backedUpNow(account);
      final confirmed = await _confirmedOnQuark(local);
      if (_account()?.key != account.key) return _set(PhoneFreeUpPhase.idle);
      _backedUp = confirmed;
      _checkedKey = account.key;
      _set(PhoneFreeUpPhase.ready);
    } catch (e) {
      debugPrint('[phone_free_up_controller.dart] Check failed: $e');
      _backedUp = const [];
      _checkedKey = null;
      _set(PhoneFreeUpPhase.failed, error: e);
    }
  }

  Future<List<PhoneFreeUpCandidate>> _backedUpNow(
    PhoneBackupAccount account,
  ) async {
    final ledger = await _openLedger(account.key);
    final assets = await _listAssets();
    return [
      for (final asset in assets)
        if (ledger.holding(asset) case final entries?)
          (asset: asset, entries: entries),
    ];
  }

  bool _offers(PhoneBackupAsset asset) =>
      (_includeFavorites || !asset.isFavorite) &&
      (_scope == PhoneFreeUpScope.everything ||
          asset.created.isBefore(
            _now().subtract(PhoneBackupConfig.freeUpMinAge),
          ));

  static int _bytesOf(Iterable<PhoneFreeUpCandidate> candidates) => candidates
      .expand((candidate) => candidate.entries)
      .fold(0, (sum, entry) => sum + entry.size);

  /// Deletes [candidates] from the phone, each only once the Quark has said
  /// just now that it holds every one of its files.
  ///
  /// Anything that changed since [check] — an edit on the phone, another
  /// account signed in — drops out, and nothing beyond what [check] offered
  /// is ever added. When the Quark cannot be asked, nothing is deleted.
  Future<void> freeUp() async {
    // Ready, or ready again after a "no" to the phone's prompt.
    if (_phase != PhoneFreeUpPhase.ready &&
        _phase != PhoneFreeUpPhase.canceled) {
      return;
    }
    final offered = {for (final c in candidates) c.asset.id};
    final account = _account();
    if (account == null || account.key != _checkedKey || offered.isEmpty) {
      return _set(PhoneFreeUpPhase.ready);
    }
    _freedCount = 0;
    _freedBytes = 0;
    _set(PhoneFreeUpPhase.deleting);
    final List<PhoneFreeUpCandidate> confirmed;
    try {
      final now = [
        for (final candidate in await _backedUpNow(account))
          if (offered.contains(candidate.asset.id) && _offers(candidate.asset))
            candidate,
      ];
      confirmed = await _confirmedOnQuark(now);
    } catch (e) {
      debugPrint('[phone_free_up_controller.dart] Not confirmed: $e');
      return _set(PhoneFreeUpPhase.failed, error: e);
    }
    if (confirmed.isEmpty) return _set(PhoneFreeUpPhase.unconfirmed);

    // One prompt per batch. A "no" to any of them stops there.
    PhoneFreeUpDeletion? refused;
    final removed = <String>{};
    for (
      var start = 0;
      start < confirmed.length;
      start += PhoneBackupConfig.freeUpBatchSize
    ) {
      final batch = confirmed
          .skip(start)
          .take(PhoneBackupConfig.freeUpBatchSize)
          .map((candidate) => candidate.asset.id)
          .toList();
      final asked = batch.toSet();
      final PhoneFreeUpDeletion deletion;
      try {
        deletion = await _deleteAssets(batch);
      } catch (e) {
        debugPrint('[phone_free_up_controller.dart] Delete failed: $e');
        if (removed.isEmpty) return _set(PhoneFreeUpPhase.failed, error: e);
        break;
      }
      if (deletion case PhoneFreeUpDeleted(:final ids) when ids.isNotEmpty) {
        // Only ids this batch asked about: the phone answers for nothing else.
        removed.addAll(ids.where(asked.contains));
        continue;
      }
      refused = deletion;
      break;
    }
    if (removed.isEmpty) {
      return _set(
        refused is PhoneFreeUpUnsupported
            ? PhoneFreeUpPhase.unsupported
            : PhoneFreeUpPhase.canceled,
      );
    }
    final gone = [
      for (final candidate in confirmed)
        if (removed.contains(candidate.asset.id)) candidate,
    ];
    _freedCount = gone.length;
    _freedBytes = _bytesOf(gone);
    _backedUp = [
      for (final candidate in _backedUp)
        if (!removed.contains(candidate.asset.id)) candidate,
    ];
    _set(PhoneFreeUpPhase.freed);
  }

  /// The candidates whose every file's hash the Quark says it holds now.
  /// Throws when it cannot be asked.
  Future<List<PhoneFreeUpCandidate>> _confirmedOnQuark(
    List<PhoneFreeUpCandidate> candidates,
  ) async {
    final known = await PhotoHashesService.knownHashesBatched([
      for (final candidate in candidates)
        for (final entry in candidate.entries) entry.sha256,
    ], knownHashes: _knownHashes);
    return [
      for (final candidate in candidates)
        if (candidate.entries.isNotEmpty &&
            candidate.entries.every((entry) => known.contains(entry.sha256)))
          candidate,
    ];
  }
}
