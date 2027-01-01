import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:quark/controllers/vault_autofill_controller.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_autofill_quicktype.dart';
import 'package:quark/utils/error_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Manages opt-in iOS QuickType login suggestions through
/// `ASCredentialIdentityStore` (#3599).
///
/// Because `ASPasswordCredentialIdentity` stores site domains and usernames
/// unencrypted in iOS's identity store outside Quark's vault encryption, this
/// feature is off by default and strictly opt-in per device. While enabled and
/// the vault is unlocked, the controller syncs only password-free metadata
/// (`domain`, `username`, and `<accountKey>:<itemId>`) after every unlock,
/// item edit, deletion, and ciphertext cache update, doing nothing if Quark is
/// not enabled as an AutoFill provider in iOS Settings.
///
/// The store is emptied and the opt-in is reset to off when the user turns
/// the setting off, on sign-out, account or Quark switch, when the vault is
/// deleted or started over, when biometric unlock is turned off or locked out
/// (invalidated, stale, or unavailable), on `401 Unauthorized`, or when the
/// shared autofill ciphertext cache is wiped. A normal manual or idle vault
/// lock keeps the opted-in entries because iOS requires Face ID or Touch ID
/// before filling any QuickType suggestion.
///
/// Every collaborator is injectable as a function parameter with a real
/// default so unit tests pass fakes without a mocking library.
class VaultAutofillQuickTypeController extends ChangeNotifier {
  /// Builds a controller. [supported] defaults to iOS only, and QuickType
  /// remains hidden until [isExtensionAvailable] confirms the native channel
  /// and `CredentialProvider.appex` bundle are available (#6029).
  VaultAutofillQuickTypeController({
    bool? supported,
    Future<bool> Function()? isExtensionAvailable,
    Future<bool> Function()? readOptIn,
    Future<void> Function(bool enabled)? writeOptIn,
    Future<bool> Function()? isProviderEnabled,
    Future<bool> Function(List<VaultAutofillQuickTypeIdentity> identities)?
    replaceIdentities,
    Future<void> Function()? removeAllIdentities,
    Future<String?> Function()? accountKey,
  }) : _platformSupported =
           supported ?? vaultAutofillQuickTypeStore.isSupported,
       _extensionAvailable = supported != null && isExtensionAvailable == null
           ? supported
           : false,
       _isExtensionAvailable =
           isExtensionAvailable ??
           (supported != null
               ? () async => supported
               : vaultAutofillQuickTypeStore.isExtensionAvailable),
       _readOptIn = readOptIn ?? _defaultReadOptIn,
       _writeOptIn = writeOptIn ?? _defaultWriteOptIn,
       _isProviderEnabled =
           isProviderEnabled ?? vaultAutofillQuickTypeStore.isProviderEnabled,
       _replaceIdentities =
           replaceIdentities ?? vaultAutofillQuickTypeStore.replaceIdentities,
       _removeAllIdentities =
           removeAllIdentities ??
           vaultAutofillQuickTypeStore.removeAllIdentities,
       _accountKey = accountKey ?? _defaultAccountKey;

  /// The app's controller, started once at launch in `lib/main.dart`.
  static final VaultAutofillQuickTypeController instance =
      VaultAutofillQuickTypeController();

  final bool _platformSupported;
  final Future<bool> Function() _isExtensionAvailable;
  final Future<bool> Function() _readOptIn;
  final Future<void> Function(bool enabled) _writeOptIn;
  final Future<bool> Function() _isProviderEnabled;
  final Future<bool> Function(List<VaultAutofillQuickTypeIdentity> identities)
  _replaceIdentities;
  final Future<void> Function() _removeAllIdentities;
  final Future<String?> Function() _accountKey;

  Listenable? _session;
  Listenable? _host;
  VaultController? _vault;
  VaultAutofillController? _autofill;

  VaultStatus? _vaultStatus;
  bool? _vaultBiometricEnabled;
  int? _vaultRevision;
  DateTime? _autofillLastSyncedAt;

  bool _extensionAvailable;
  bool _started = false;
  bool _disposed = false;
  bool _enabled = false;
  bool _busy = false;
  bool? _providerEnabled;
  bool _hasSynced = false;
  bool _lastRequestedEnabled = false;
  Object? _error;

  /// Last identity list confirmed stored by iOS, so UI-only vault changes
  /// (search/folder filter) do not churn the OS store.
  List<VaultAutofillQuickTypeIdentity>? _lastSyncedIdentities;

  /// Serializes every preference and OS identity store mutation.
  Future<void> _queue = Future.value();

  /// Incremented on sign-out, account/host switch, opt-out, or revocation so
  /// an in-flight sync never writes stale identities after a clear.
  int _generation = 0;

  /// Whether this device and build support iOS QuickType credential identities.
  bool get isSupported => _platformSupported && _extensionAvailable;

  /// Whether the user has opted into showing Quark logins above the keyboard.
  bool get enabled => _enabled;

  /// Whether toggling the setting is currently running.
  bool get isBusy => _busy;

  /// Whether Quark is enabled as an AutoFill provider in iOS Settings, or null
  /// before the first check.
  bool? get providerEnabled => _providerEnabled;

  /// Whether identities have been written to the OS store in this session.
  bool get hasSynced => _hasSynced;

  /// Whether the user opted in while the vault was still locked and needs to
  /// unlock Vault once to populate the store.
  bool get needsVaultUnlock =>
      _enabled &&
      _providerEnabled != false &&
      !_hasSynced &&
      _vault?.status != VaultStatus.unlocked;

  /// The last error from toggling the setting, formatted through `Errors`.
  Object? get error => _error;

  /// Whether the last user toggle attempt was turning the setting on (`true`)
  /// or off (`false`), used by `Errors.vaultAutofillQuickType`.
  bool get lastRequestedEnabled => _lastRequestedEnabled;

  /// Starts listening to session, host, vault, and autofill cache lifecycle
  /// events, and hydrates the saved opt-in preference. Safe to call once.
  void start({
    Listenable? session,
    Listenable? host,
    VaultController? vault,
    VaultAutofillController? autofill,
  }) {
    if (!_platformSupported || _started || _disposed) return;
    _started = true;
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
    if (autofill != null) {
      _autofill = autofill..addListener(_onAutofillChanged);
      _autofillLastSyncedAt = autofill.lastSyncedAt;
    }
    unawaited(_enqueue(_hydrate));
  }

  /// Turns QuickType suggestions on or off.
  ///
  /// When turning on: persists the opt-in, checks iOS provider state, and if
  /// the vault is already unlocked, immediately replaces the OS identity store
  /// with password-free metadata. If replacing fails, wipes the store, reverts
  /// the opt-in to off, and records [error].
  ///
  /// When turning off: removes all identities from the OS store first, then
  /// clears the saved preference. If clearing the OS store fails, keeps the
  /// switch on and records [error] so the user can retry.
  Future<bool> setEnabled(bool next) async {
    if (!isSupported || _disposed) return false;
    _busy = true;
    _error = null;
    _lastRequestedEnabled = next;
    notifyListeners();

    var succeeded = false;
    await _enqueue(() async {
      if (_disposed) return;
      final generation = _generation;
      if (next) {
        try {
          final key = await _accountKey();
          if (generation != _generation || _disposed) return;
          if (key == null || !VaultAutofillCache.isValidAccountKey(key)) {
            _enabled = false;
            return;
          }
          await _writeOptIn(true);
          if (generation != _generation || _disposed) {
            await _bestEffortWriteOptIn(false);
            return;
          }
          _enabled = true;
          _lastSyncedIdentities = null;
          _hasSynced = false;
          _providerEnabled = await _isProviderEnabled();
          if (generation != _generation || _disposed) return;
          if (_vault?.status == VaultStatus.unlocked) {
            await _sync(generation, throwOnFailure: true);
          }
          succeeded = true;
        } catch (e) {
          if (e is MissingPluginException) {
            _extensionAvailable = false;
          }
          _enabled = false;
          _lastSyncedIdentities = null;
          _hasSynced = false;
          await _bestEffortWipe();
          await _bestEffortWriteOptIn(false);
          _error = e;
        }
      } else {
        try {
          await _removeAllIdentities();
          _lastSyncedIdentities = null;
          _hasSynced = false;
          _enabled = false;
          await _writeOptIn(false);
          succeeded = true;
        } catch (e) {
          if (e is MissingPluginException) {
            _extensionAvailable = false;
            _enabled = false;
          }
          _error = e;
        }
      }
    });

    if (!_disposed) {
      _busy = false;
      notifyListeners();
    }
    return succeeded;
  }

  /// Queries whether the native extension and iOS AutoFill provider are enabled
  /// and, if opted in and unlocked, syncs immediately when the provider just
  /// became enabled.
  Future<void> refreshProviderState() {
    if (!_platformSupported || _disposed) return Future.value();
    final generation = _generation;
    return _enqueue(() async {
      if (generation != _generation || _disposed) return;
      final available = await _probeExtensionAvailable();
      if (generation != _generation || _disposed) return;
      if (!available) {
        final changed = _extensionAvailable || _enabled;
        _markExtensionUnavailable();
        if (changed && !_disposed) notifyListeners();
        return;
      }
      final availabilityChanged = !_extensionAvailable;
      _extensionAvailable = true;
      final bool providerOn;
      try {
        providerOn = await _isProviderEnabled();
      } on MissingPluginException {
        _markExtensionUnavailable();
        if (!_disposed) notifyListeners();
        return;
      }
      if (generation != _generation || _disposed) return;
      final changed = availabilityChanged || _providerEnabled != providerOn;
      _providerEnabled = providerOn;
      if (providerOn &&
          _enabled &&
          !_hasSynced &&
          _vault?.status == VaultStatus.unlocked) {
        await _sync(generation);
      } else if (changed && !_disposed) {
        notifyListeners();
      }
    });
  }

  /// Replaces the OS identity store from the currently unlocked vault if opted
  /// in. Does nothing when off or locked.
  Future<void> syncNow() {
    if (!isSupported || _disposed) return Future.value();
    final generation = _generation;
    return _enqueue(() async {
      if (generation != _generation || _disposed) return;
      _lastSyncedIdentities = null;
      await _sync(generation);
    });
  }

  /// Cancels in-flight work, turns off the opt-in, and empties the OS store.
  Future<void> clear() {
    if (!_platformSupported || _disposed) return Future.value();
    _generation++;
    _enabled = false;
    _lastSyncedIdentities = null;
    _hasSynced = false;
    _error = null;
    notifyListeners();
    if (!_extensionAvailable) return Future.value();
    return _enqueue(_revokeCleanup);
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _session?.removeListener(_onSessionChanged);
    _host?.removeListener(_onSessionChanged);
    _vault?.removeListener(_onVaultChanged);
    _autofill?.removeListener(_onAutofillChanged);
    super.dispose();
  }

  Future<bool> _probeExtensionAvailable() async {
    try {
      return await _isExtensionAvailable();
    } catch (_) {
      return false;
    }
  }

  void _markExtensionUnavailable() {
    _extensionAvailable = false;
    _enabled = false;
    _providerEnabled = null;
    _lastSyncedIdentities = null;
    _hasSynced = false;
    _error = null;
  }

  Future<void> _hydrate() async {
    final generation = _generation;
    final available = await _probeExtensionAvailable();
    if (generation != _generation || _disposed) return;
    if (!available) {
      _markExtensionUnavailable();
      if (!_disposed) notifyListeners();
      return;
    }
    _extensionAvailable = true;
    var saved = false;
    try {
      saved = await _readOptIn();
    } catch (e) {
      debugPrint(
        '[vault_autofill_quicktype_controller.dart] opt-in read failed: '
        '${e.runtimeType}',
      );
      saved = false;
    }
    if (generation != _generation || _disposed) return;
    _enabled = saved;
    if (!saved) {
      await _bestEffortWipe();
      if (!_disposed) notifyListeners();
      return;
    }
    try {
      _providerEnabled = await _isProviderEnabled();
    } on MissingPluginException {
      _markExtensionUnavailable();
      if (!_disposed) notifyListeners();
      return;
    }
    if (generation != _generation || _disposed) return;
    notifyListeners();
    if (_vault?.status == VaultStatus.unlocked) {
      await _sync(generation);
    }
  }

  Future<void> _sync(int generation, {bool throwOnFailure = false}) async {
    final vault = _vault;
    if (!isSupported ||
        !_enabled ||
        _disposed ||
        generation != _generation ||
        vault == null ||
        vault.status != VaultStatus.unlocked) {
      return;
    }
    if (vault.writesPaused) {
      await _bestEffortWipe();
      return;
    }

    final key = await _accountKey();
    if (generation != _generation || _disposed || !_enabled) return;
    if (key == null || !VaultAutofillCache.isValidAccountKey(key)) {
      await _bestEffortWipe();
      return;
    }

    final identities = VaultAutofillQuickTypeIdentity.fromVaultEntries(
      accountKey: key,
      items: vault.entries,
    );
    if (_lastSyncedIdentities != null &&
        _providerEnabled == true &&
        listEquals(identities, _lastSyncedIdentities)) {
      return;
    }

    try {
      final stored = await _replaceIdentities(identities);
      if (generation != _generation || _disposed || !_enabled) {
        // Opt-out, sign-out, or lockout raced with the channel call: ensure
        // nothing from this stale sync remains in the OS store.
        await _bestEffortWipe();
        return;
      }
      _providerEnabled = stored;
      if (stored) {
        _lastSyncedIdentities = identities;
        _hasSynced = true;
        _error = null;
      } else {
        _lastSyncedIdentities = null;
        _hasSynced = false;
      }
      notifyListeners();
    } catch (e) {
      if (e is MissingPluginException) {
        _markExtensionUnavailable();
        if (!_disposed) notifyListeners();
      } else {
        await _bestEffortWipe();
      }
      if (throwOnFailure) rethrow;
      debugPrint(
        '[vault_autofill_quicktype_controller.dart] sync failed: '
        '${e.runtimeType}',
      );
    }
  }

  Future<void> _bestEffortWipe() async {
    _lastSyncedIdentities = null;
    _hasSynced = false;
    try {
      await _removeAllIdentities();
    } catch (_) {
      // Best-effort cleanup.
    }
  }

  Future<void> _bestEffortWriteOptIn(bool value) async {
    try {
      await _writeOptIn(value);
    } catch (_) {
      // Best-effort cleanup.
    }
  }

  Future<void> _revokeCleanup() async {
    await _bestEffortWipe();
    await _bestEffortWriteOptIn(false);
  }

  void _revoke() {
    _generation++;
    final changed = _enabled || _hasSynced || _error != null;
    _enabled = false;
    _lastSyncedIdentities = null;
    _hasSynced = false;
    _error = null;
    if (_extensionAvailable) {
      unawaited(_enqueue(_revokeCleanup));
    }
    if (changed && !_disposed) {
      notifyListeners();
    }
  }

  Future<void> _enqueue(Future<void> Function() run) =>
      _queue = _queue.then((_) => run()).catchError((Object e) {
        debugPrint(
          '[vault_autofill_quicktype_controller.dart] queue error: '
          '${e.runtimeType}',
        );
      });

  void _onSessionChanged() {
    _revoke();
  }

  void _onAutofillChanged() {
    final autofill = _autofill;
    if (autofill == null) return;
    final next = autofill.lastSyncedAt;
    final previous = _autofillLastSyncedAt;
    _autofillLastSyncedAt = next;

    if (previous != null && next == null) {
      // Ciphertext cache was wiped (401, remote deletion, biometric revoke,
      // or explicit clear).
      _revoke();
      return;
    }
    if (next != null &&
        next != previous &&
        _enabled &&
        _vault?.status == VaultStatus.unlocked) {
      _lastSyncedIdentities = null;
      final generation = _generation;
      unawaited(_enqueue(() => _sync(generation)));
    }
  }

  void _onVaultChanged() {
    final vault = _vault;
    if (vault == null) return;

    final status = vault.status;
    final biometricEnabled = vault.biometricEnabled;
    final revision = vault.autofillRevision;
    final previousStatus = _vaultStatus;
    final previousBiometric = _vaultBiometricEnabled;
    final previousRevision = _vaultRevision;

    _vaultStatus = status;
    _vaultBiometricEnabled = biometricEnabled;
    _vaultRevision = revision;

    final vaultDeleted =
        status == VaultStatus.noVault &&
        (previousStatus != VaultStatus.noVault || _enabled);
    final biometricDisabled = previousBiometric == true && !biometricEnabled;
    final biometricLockedOut = _isBiometricLockoutError(vault.formError);
    final unauthorized = _isUnauthorizedError(vault.error);

    if (vaultDeleted ||
        biometricDisabled ||
        biometricLockedOut ||
        unauthorized) {
      _revoke();
      return;
    }

    if (vault.writesPaused) {
      unawaited(_enqueue(_bestEffortWipe));
      return;
    }

    if (status != VaultStatus.unlocked) {
      // Normal manual or idle lock keeps the OS identity store intact because
      // every fill still requires biometric confirmation; clear the cached
      // diff so the next unlock replaces the store freshly.
      _lastSyncedIdentities = null;
      if (previousStatus == VaultStatus.unlocked && !_disposed) {
        notifyListeners();
      }
      return;
    }

    if (!_enabled) {
      if (previousStatus != VaultStatus.unlocked && !_disposed) {
        notifyListeners();
      }
      return;
    }

    if (previousStatus != VaultStatus.unlocked ||
        revision != previousRevision) {
      _lastSyncedIdentities = null;
      final generation = _generation;
      unawaited(_enqueue(() => _sync(generation)));
    }
  }

  static bool _isBiometricLockoutError(Object? error) {
    if (error is! MessageException) return false;
    return error.message == Errors.vaultBiometricChanged ||
        error.message == Errors.vaultBiometricStale ||
        error.message == Errors.vaultBiometricUnavailable;
  }

  static bool _isUnauthorizedError(Object? error) =>
      error is UnauthorizedException ||
      (error is ApiException && error.statusCode == 401);

  static Future<bool> _defaultReadOptIn() async =>
      (await SharedPreferences.getInstance()).getBool(
        vaultAutofillQuickTypePrefKey,
      ) ??
      false;

  static Future<void> _defaultWriteOptIn(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    if (enabled) {
      await prefs.setBool(vaultAutofillQuickTypePrefKey, true);
    } else {
      await prefs.remove(vaultAutofillQuickTypePrefKey);
    }
  }

  static Future<String?> _defaultAccountKey() async {
    final settings = AppSettings.instance;
    final host = settings.activeHost;
    if (host == null || settings.sessionToken == null) return null;
    final username =
        settings.username ?? (await AuthService.checkStatus()).username;
    return VaultAutofillCache.accountKey(host: host, username: username);
  }
}
