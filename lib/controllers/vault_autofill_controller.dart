import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/models/vault_key.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/services/vault_integrity.dart';
import 'package:quark/services/vault_integrity_pin_store.dart';
import 'package:quark/services/vault_service.dart';
import 'package:quark/utils/error_text.dart';

/// The signed-in account an autofill cache belongs to: the Quark's address
/// and the username signed in there (#3596).
typedef VaultAutofillAccount = ({String host, String username});

/// Keeps the signed-in account's encrypted vault items and connection info in
/// the shared native autofill cache (#3596, #3706).
///
/// The cache holds only ciphertext from `GET /api/v1/vault/items` (already
/// encrypted under the 32-byte vault key cached in the platform keystore by
/// #5291), paired with the non-secret `keyFingerprint`, the Quark address,
/// the username, and the sync timestamp. Because reading the fingerprint and
/// fetching ciphertext need neither biometrics nor the vault password, the
/// cache stays current on startup, unlock, local edits, and `vault_changed` /
/// `resync` events even while the vault page is locked.
///
/// When biometric unlock is turned off for the account, or on sign-out,
/// account or Quark switch, vault deletion, or `401 Unauthorized`, the cache
/// is wiped. Transient network errors leave the last cache intact so native
/// autofill keeps working offline.
///
/// Never handles plaintext vault items, passwords, session tokens, or raw
/// vault keys, and never logs secrets. Every collaborator is injectable for
/// unit tests.
class VaultAutofillController extends ChangeNotifier {
  /// Builds a controller. [enabled] defaults to iOS and Android, the platforms
  /// with native autofill.
  VaultAutofillController({
    Future<AccountCrypto> Function()? loadCrypto,
    Future<WrappedVaultKey?> Function()? fetchKey,
    Future<VaultIntegrityState?> Function()? fetchState,
    Future<List<VaultCiphertext>> Function()? listItems,
    Future<VaultAutofillAccount?> Function()? account,
    VaultBiometricKeystore? biometricKeystore,
    VaultIntegrityPinStore? integrityPinStore,
    VaultAutofillCacheStore? cacheStore,
    DateTime Function()? now,
    bool? enabled,
  }) : _loadCrypto = loadCrypto ?? AccountCrypto.load,
       _fetchKey = fetchKey ?? VaultService.fetchKey,
       _fetchState =
           fetchState ??
           (listItems != null
               ? () async => VaultIntegrityState(
                   counter: 0,
                   manifest: null,
                   items: await listItems(),
                 )
               : VaultService.fetchState),
       _account = account ?? _signedInAccount,
       _biometricKeystore = biometricKeystore ?? vaultBiometricKeystore,
       _integrityPinStore = integrityPinStore ?? vaultIntegrityPinStore,
       _cacheStore = cacheStore ?? vaultAutofillCacheStore,
       _now = now ?? DateTime.now,
       _enabled =
           enabled ??
           (!kIsWeb &&
               (defaultTargetPlatform == TargetPlatform.iOS ||
                   defaultTargetPlatform == TargetPlatform.android));

  /// The app's controller, started once at launch in `lib/main.dart`.
  static final VaultAutofillController instance = VaultAutofillController();

  final Future<AccountCrypto> Function() _loadCrypto;
  final Future<WrappedVaultKey?> Function() _fetchKey;
  final Future<VaultIntegrityState?> Function() _fetchState;
  final Future<VaultAutofillAccount?> Function() _account;
  final VaultBiometricKeystore _biometricKeystore;
  final VaultIntegrityPinStore _integrityPinStore;
  final VaultAutofillCacheStore _cacheStore;
  final DateTime Function() _now;
  final bool _enabled;

  AccountCrypto? _crypto;

  StreamSubscription<FileEvent>? _events;
  Listenable? _session;
  Listenable? _host;
  VaultController? _vault;
  VaultStatus? _vaultStatus;
  bool? _vaultBiometricEnabled;
  int? _vaultRevision;
  bool _started = false;
  bool _disposed = false;

  /// Every write and wipe runs in order on this chain.
  Future<void> _queue = Future.value();

  /// Coalesces bursts of `vault_changed` events into one follow-up sync.
  bool _syncScheduled = false;

  /// Bumped on sign-out, account or host switch, feature disable, or [clear],
  /// so an in-flight fetch never writes stale data after a wipe.
  int _generation = 0;

  DateTime? _lastSyncedAt;

  /// When the cache was last written in this app session, or null when no
  /// cache is currently written.
  DateTime? get lastSyncedAt => _lastSyncedAt;

  /// Whether [lastSyncedAt] is older than [VaultAutofillCache.staleAfter].
  bool get isStale {
    final synced = _lastSyncedAt;
    if (synced == null) return false;
    return _now().toUtc().difference(synced.toUtc()) >
        VaultAutofillCache.staleAfter;
  }

  /// Starts following server events, session/host changes, and [vault], and
  /// performs an initial sync. Safe to call once at startup; tests pass fakes.
  void start({
    Stream<FileEvent>? events,
    Listenable? session,
    Listenable? host,
    VaultController? vault,
  }) {
    if (!_enabled || _started || _disposed) return;
    _started = true;
    _events = (events ?? EventsService.instance.events).listen(_onEvent);
    _session = (session ?? AppSettings.instance.sessionTokenNotifier)
      ..addListener(_onSessionChanged);
    if (host != null) {
      _host = host..addListener(_onSessionChanged);
    } else if (session == null) {
      _host = AppSettings.instance.activeHostNotifier
        ..addListener(_onSessionChanged);
    }
    if (vault != null) {
      _vault = vault..addListener(_onVaultChanged);
      _vaultStatus = vault.status;
      _vaultBiometricEnabled = vault.biometricEnabled;
      _vaultRevision = vault.autofillRevision;
    }
    unawaited(refresh());
  }

  /// Refreshes the signed-in account's ciphertext cache from the Quark when
  /// biometric unlock is enabled for it, or wipes the cache when signed out,
  /// disabled, or the vault is gone.
  Future<void> refresh() {
    if (!_enabled || _disposed) return Future.value();
    if (_syncScheduled) return _queue;
    _syncScheduled = true;
    final scheduledGeneration = _generation;
    return _enqueue(() async {
      _syncScheduled = false;
      if (scheduledGeneration != _generation || _disposed) return;
      await _sync(scheduledGeneration);
    });
  }

  /// Cancels any in-flight write and wipes every cached autofill file.
  Future<void> clear() {
    if (!_enabled || _disposed) return Future.value();
    _generation++;
    _syncScheduled = false;
    return _enqueue(_wipe);
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _events?.cancel();
    _session?.removeListener(_onSessionChanged);
    _host?.removeListener(_onSessionChanged);
    _vault?.removeListener(_onVaultChanged);
    super.dispose();
  }

  Future<void> _sync(int generation) async {
    if (_vault?.writesPaused == true) {
      await _wipe();
      return;
    }

    final account = await _account();
    if (generation != _generation || _disposed) return;
    if (account == null) {
      await _wipe();
      return;
    }
    final accountKey = VaultAutofillCache.accountKey(
      host: account.host,
      username: account.username,
    );
    if (accountKey == null) {
      await _wipe();
      return;
    }

    // Only keep a cache on disk when the account has a cached vault key in
    // the platform biometric keystore (#5291). Reading the fingerprint never
    // prompts for biometrics.
    final fingerprint = await _biometricKeystore.readFingerprint(accountKey);
    if (generation != _generation || _disposed) return;
    if (fingerprint == null) {
      await _wipe();
      return;
    }

    final wrappedKey = await _fetchKey();
    if (generation != _generation || _disposed) return;
    if (wrappedKey == null) {
      await _wipe();
      return;
    }

    final state = await _fetchState();
    if (generation != _generation || _disposed) return;
    if (state == null || _vault?.writesPaused == true) {
      await _wipe();
      return;
    }

    // Re-check the keystore fingerprint right before verifying and writing so
    // disabling or rotating the key mid-fetch never leaves a stale cache.
    final currentFingerprint = await _biometricKeystore.readFingerprint(
      accountKey,
    );
    if (generation != _generation || _disposed) return;
    if (currentFingerprint == null ||
        !listEquals(currentFingerprint, fingerprint)) {
      await _wipe();
      return;
    }

    final pinResult = await _integrityPinStore.read(accountKey);
    if (generation != _generation || _disposed) return;
    final crypto = _crypto ??= await _loadCrypto();
    if (generation != _generation || _disposed) return;

    final unkeyedOk = VaultIntegrityCodec.verifyUnkeyedState(
      hash256: (message) =>
          crypto.sodium.crypto.genericHash(message: message, outLen: 32),
      expectedKeyFp: currentFingerprint,
      state: state,
      pinResult: pinResult,
    );
    final macOk =
        state.manifest == null ||
        (_vault?.verifyManifestMacIfUnlocked(state.manifest!) ?? true);
    if (!unkeyedOk || !macOk || _vault?.writesPaused == true) {
      await _wipe();
      return;
    }

    final syncedAt = _now().toUtc();
    final payload = VaultAutofillCache.encode(
      host: account.host,
      username: account.username,
      keyFingerprint: currentFingerprint,
      counter: state.counter,
      manifest: state.manifest,
      items: state.items,
      syncedAt: syncedAt,
    );
    await _cacheStore.write(accountKey, payload);
    if (generation != _generation || _disposed) return;
    _setLastSyncedAt(syncedAt);
  }

  Future<void> _wipe() async {
    await _cacheStore.clear();
    if (!_disposed) {
      _setLastSyncedAt(null);
    }
  }

  void _setLastSyncedAt(DateTime? value) {
    if (_lastSyncedAt == value) return;
    _lastSyncedAt = value;
    notifyListeners();
  }

  Future<void> _enqueue(Future<void> Function() run) {
    final generationAtEnqueue = _generation;
    return _queue = _queue.then((_) => run()).catchError((Object e) async {
      // A revoked session wipes the local cache; transient errors leave the
      // last valid cache intact for offline autofill. Never log secrets or
      // raw exception details.
      if ((e is UnauthorizedException ||
              (e is ApiException && e.statusCode == 401)) &&
          generationAtEnqueue == _generation &&
          !_disposed) {
        try {
          await _wipe();
        } catch (_) {
          // Best-effort cleanup.
        }
        return;
      }
      debugPrint(
        '[vault_autofill_controller.dart] sync skipped: ${e.runtimeType}',
      );
    });
  }

  void _onEvent(FileEvent event) {
    if (event.kind == 'vault_changed' || event.kind == 'resync') {
      unawaited(refresh());
    }
  }

  void _onSessionChanged() {
    _generation++;
    _syncScheduled = false;
    unawaited(_enqueue(_wipe));
    unawaited(refresh());
  }

  void _onVaultChanged() {
    final vault = _vault;
    if (vault == null) return;
    final status = vault.status;
    final biometricEnabled = vault.biometricEnabled;
    final revision = vault.autofillRevision;

    final statusChanged = status != _vaultStatus;
    final revisionChanged = revision != _vaultRevision;

    final turnedOff = _vaultBiometricEnabled == true && !biometricEnabled;
    final turnedOn = _vaultBiometricEnabled == false && biometricEnabled;

    _vaultStatus = status;
    _vaultBiometricEnabled = biometricEnabled;
    _vaultRevision = revision;

    if (turnedOff || vault.writesPaused) {
      _generation++;
      _syncScheduled = false;
      unawaited(_enqueue(_wipe));
      return;
    }
    if (turnedOn ||
        revisionChanged ||
        (statusChanged &&
            (status == VaultStatus.unlocked ||
                status == VaultStatus.noVault))) {
      unawaited(refresh());
    }
  }

  /// The account signed in on the active Quark, or null when signed out.
  static Future<VaultAutofillAccount?> _signedInAccount() async {
    final settings = AppSettings.instance;
    final host = settings.activeHost;
    if (host == null || settings.sessionToken == null) return null;
    final username =
        settings.username ?? (await AuthService.checkStatus()).username;
    return username == null ? null : (host: host, username: username);
  }
}
