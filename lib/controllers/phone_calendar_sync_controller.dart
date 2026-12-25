import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:quark/models/phone_calendar_sync_ledger.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/phone_calendar.dart';
import 'package:quark/services/phone_calendar_ledger_store.dart';
import 'package:quark/services/phone_calendar_sync_engine.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_calendar_sync_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Active `(host, accountKey, calendarTitle)` scope for
/// [PhoneCalendarSyncController] (#5485).
typedef PhoneCalendarSyncScope = ({
  String host,
  String accountKey,
  String calendarTitle,
});

/// Coordinates foreground two-way phone calendar sync, realtime eventbus and
/// native calendar change debouncing, permissions, scope toggles, bulk-removal
/// prompts, and sign-out cleanup (#4890, #5485).
class PhoneCalendarSyncController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller over injectable dependencies.
  PhoneCalendarSyncController({
    PhoneCalendarSyncEngine? engine,
    PhoneCalendar? phoneCalendar,
    PhoneCalendarLedgerStore? ledgerStore,
    PhoneCalendarSyncScope? Function()? currentScope,
    Stream<FileEvent> Function()? serverEvents,
    ValueListenable<String?> Function()? session,
    DateTime Function()? clock,
    Duration changeDebounce = PhoneCalendarSyncConfig.changeDebounce,
  }) : _providedEngine = engine,
       _providedPhoneCalendar = phoneCalendar,
       _providedLedgerStore = ledgerStore,
       _clock = clock ?? DateTime.now,
       _currentScope = currentScope ?? _defaultScope,
       _serverEvents = serverEvents ?? _defaultServerEvents,
       _session = session ?? _defaultSession,
       _changeDebounce = changeDebounce;

  /// App-wide singleton started at launch in `main.dart`.
  static final PhoneCalendarSyncController instance =
      PhoneCalendarSyncController();

  final PhoneCalendarSyncEngine? _providedEngine;
  final PhoneCalendar? _providedPhoneCalendar;
  final PhoneCalendarLedgerStore? _providedLedgerStore;

  late final PhoneCalendar _phoneCalendar =
      _providedPhoneCalendar ??
      _providedEngine?.phoneCalendar ??
      PhoneCalendar.platform;
  late final PhoneCalendarLedgerStore _ledgerStore =
      _providedLedgerStore ??
      _providedEngine?.ledgerStore ??
      PhoneCalendarLedgerStore.platform;
  late final PhoneCalendarSyncEngine _engine =
      _providedEngine ??
      PhoneCalendarSyncEngine(
        phoneCalendar: _phoneCalendar,
        ledgerStore: _ledgerStore,
        clock: _clock,
      );
  final PhoneCalendarSyncScope? Function() _currentScope;
  final Stream<FileEvent> Function() _serverEvents;
  final ValueListenable<String?> Function() _session;
  final DateTime Function() _clock;
  final Duration _changeDebounce;

  StreamSubscription<FileEvent>? _serverSub;
  StreamSubscription<void>? _nativeSub;
  AppLifecycleListener? _lifecycle;
  ValueListenable<String?>? _sessionNotifier;
  Timer? _debounceTimer;

  bool _started = false;
  bool _loaded = false;
  bool _isSyncing = false;
  bool _needsCloudContainer = false;
  PhoneCalendarAccess _access = PhoneCalendarAccess.notAsked;
  PhoneCalendarSyncLedger? _ledger;
  PhoneCalendarSyncScope? _lastSignedInScope;
  Object? _lastError;
  int _remoteMutationRevision = 0;

  /// Whether this platform supports native phone calendar sync (iOS & Android).
  bool get isSupported => _phoneCalendar.isSupported;

  /// Whether initial ledger & permission state has loaded.
  bool get isLoaded => _loaded;

  /// Whether phone calendar sync is enabled for the active `(host, account)`.
  bool get isEnabled => _ledger?.enabled ?? false;

  /// Whether a sync or state transition is actively running.
  bool get isSyncing => _isSyncing;

  /// Current OS calendar permission status.
  PhoneCalendarAccess get access => _access;

  /// True when sync is enabled, calendar permission is granted, and no fatal
  /// error or pending cloud confirmation is preventing sync on this device.
  bool get isHealthy =>
      isSupported &&
      isEnabled &&
      _access == PhoneCalendarAccess.allowed &&
      !_needsCloudContainer &&
      !hasFatalError &&
      (_lastError == null || lastSyncedAt != null);

  /// True when iOS refused local calendar creation because the phone keeps all
  /// calendars in iCloud and the user has not yet confirmed using iCloud.
  bool get needsCloudConfirmation => _needsCloudContainer;

  /// Whether the phone's `Quark` calendar container is stored in a cloud
  /// account such as iCloud.
  bool get isCloudContainer => _ledger?.isCloudContainer ?? false;

  /// Whether the user has explicitly opted into syncing private events to a
  /// cloud-backed container.
  bool get cloudPrivateOptIn => _ledger?.cloudPrivateOptIn ?? false;

  /// Whether household events for other family members are included.
  bool get includeHouseholdEvents => _ledger?.includeHouseholdEvents ?? true;

  /// Whether the user's private events (`Only I can see this`) are included.
  bool get includePrivateEvents =>
      _ledger?.effectiveIncludePrivateEvents ?? false;

  /// When the last sync pass finished, in UTC.
  DateTime? get lastSyncedAt => _ledger?.lastSyncedAt;

  /// Number of events held back by the bulk-removal circuit breaker waiting
  /// for user confirmation.
  int get pendingBulkRemovalCount => _ledger?.pendingBulkRemoval?.count ?? 0;

  /// Native phone events skipped because of unsupported repeat rules.
  List<PhoneCalendarSkippedEvent> get skippedNativeEvents =>
      _ledger?.skippedNativeEvents ?? const [];

  /// Number of conflict copies created during the latest sync pass that hit a
  /// two-sided core conflict.
  int get lastConflictCopiesCreated => _ledger?.lastConflictCopiesCreated ?? 0;

  /// Last error encountered during sync, if any.
  Object? get lastError => _lastError;

  /// True when the last sync pass could not reach the Quark over LAN or
  /// Remote Access.
  bool get isOfflineWaiting =>
      _lastError != null && isQuarkUnreachableError(_lastError!);

  /// True when a non-transient error occurred on the latest sync operation.
  bool get hasFatalError => _lastError != null && !isOfflineWaiting;

  /// True when calendar permission is denied or write-only while sync is on.
  bool get isPermissionBlocked =>
      isEnabled &&
      (_access == PhoneCalendarAccess.denied ||
          _access == PhoneCalendarAccess.writeOnly);

  /// Monotonic counter incremented whenever phone calendar sync pushes a
  /// create, edit, or delete to Quark so open calendar views can refresh.
  int get remoteMutationRevision => _remoteMutationRevision;

  /// Plain-language status line describing current phone calendar sync health
  /// with zero protocol jargon (#4806, #5485).
  String get statusMessage {
    if (!isSupported) {
      return 'Available on iPhone and Android.';
    }
    if (_isSyncing) {
      return "Syncing with this phone's calendar…";
    }
    if (!isEnabled) {
      if (_needsCloudContainer) {
        return 'This phone keeps calendars in iCloud.';
      }
      if (_access == PhoneCalendarAccess.denied ||
          _access == PhoneCalendarAccess.writeOnly) {
        return "Calendar access is off in this phone's Settings.";
      }
      if (_lastError != null) {
        return Errors.message(_lastError, "sync with this phone's calendar");
      }
      return 'Off on this phone.';
    }
    if (isPermissionBlocked) {
      return "Calendar access is off. Allow Calendar access in this phone's "
          'Settings to keep syncing.';
    }
    if (pendingBulkRemovalCount > 0) {
      return pendingBulkRemovalCount == 1
          ? "Sync paused — 1 event was removed from this phone's calendar."
          : 'Sync paused — $pendingBulkRemovalCount events were removed from '
                "this phone's calendar.";
    }
    if (isOfflineWaiting) {
      return 'Waiting to reach your Quark. Changes on this phone will sync '
          'when connected.';
    }
    if (_lastError != null) {
      return Errors.message(_lastError, "sync with this phone's calendar");
    }
    final synced = lastSyncedAt;
    if (synced != null) {
      return _formatRelativeSync(synced, _clock().toUtc());
    }
    return 'On and ready to sync.';
  }

  /// Loads the persisted ledger and current permission status for the active
  /// account without initiating network traffic.
  Future<void> load() async {
    if (!isSupported) {
      _loaded = true;
      notifyListeners();
      return;
    }
    final scope = _currentScope();
    try {
      _access = await _phoneCalendar.access();
      _ledger = scope == null
          ? null
          : await _ledgerStore.read(
              host: scope.host,
              accountKey: scope.accountKey,
            );
      _loaded = true;
    } catch (e) {
      debugPrint(
        '[phone_calendar_sync_controller.dart] Failed to load ledger: $e',
      );
      _loaded = true;
    }
    notifyListeners();
  }

  /// Starts app-session listeners (foreground resume, `calendar_changed`
  /// events, native phone calendar changes, and sign-out cleanup) and runs an
  /// initial foreground sync when enabled. Safe to call more than once.
  Future<void> start() async {
    if (_started || !isSupported) return;
    _started = true;
    _lastSignedInScope = _currentScope();
    _serverSub = _serverEvents().listen(_onServerEvent);
    _nativeSub = _phoneCalendar.changes.listen((_) => _onNativeChanged());
    _lifecycle = AppLifecycleListener(onResume: _onResume);
    _sessionNotifier = _session()..addListener(_onSessionChanged);
    await load();
    if (isEnabled && _currentScope() != null) {
      await syncNow();
    }
  }

  void _onServerEvent(FileEvent event) {
    if (event.kind == 'calendar_changed' || event.kind == 'resync') {
      _scheduleDebouncedSync();
    }
  }

  void _onNativeChanged() {
    // Ignore native change echoes emitted while our own sync writes are active.
    if (_isSyncing || !isEnabled) return;
    _scheduleDebouncedSync();
  }

  void _scheduleDebouncedSync() {
    if (!isEnabled || _currentScope() == null) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_changeDebounce, () {
      unawaited(syncNow());
    });
  }

  Future<void> _onResume() async {
    await load();
    if (isEnabled && _currentScope() != null) {
      await syncNow();
    }
  }

  void _onSessionChanged() {
    _debounceTimer?.cancel();
    final prev = _lastSignedInScope;
    final next = _currentScope();
    _lastSignedInScope = next;

    // Sign-out or account switch: immediately remove the previous account's
    // native Quark calendar container and wipe its local sync ledger (#5485).
    if (prev != null &&
        (next == null ||
            prev.host != next.host ||
            prev.accountKey != next.accountKey)) {
      unawaited(_wipeSignedOutScope(prev));
    }

    _lastError = null;
    _needsCloudContainer = false;
    unawaited(_reloadAfterAccountChange(next));
  }

  Future<void> _wipeSignedOutScope(PhoneCalendarSyncScope scope) async {
    try {
      await _engine.wipeOnSignOut(
        host: scope.host,
        accountKey: scope.accountKey,
      );
    } catch (e) {
      debugPrint(
        '[phone_calendar_sync_controller.dart] Sign-out cleanup failed: $e',
      );
    }
  }

  Future<void> _reloadAfterAccountChange(PhoneCalendarSyncScope? next) async {
    await load();
    if (next != null && isEnabled) {
      await syncNow();
    }
  }

  /// Turns phone calendar sync on or off for the active `(host, account)`.
  ///
  /// When turning on: requests native calendar permission if not yet asked,
  /// creates the dedicated `Quark` calendar container, and runs the initial
  /// sync. If iOS requires iCloud and [allowCloud] is false, sets
  /// [needsCloudConfirmation] to true and returns `false` so the UI can ask the
  /// user first.
  ///
  /// When turning off: deletes the dedicated `Quark` container from the phone
  /// and wipes the per-account ledger without touching events on Quark.
  Future<bool> setEnabled(bool enabled, {bool allowCloud = false}) async {
    if (!isSupported) return false;
    final scope = _currentScope();
    if (scope == null) return false;

    _debounceTimer?.cancel();
    _isSyncing = true;
    _lastError = null;
    if (allowCloud || !enabled) _needsCloudContainer = false;
    notifyListeners();

    try {
      if (enabled) {
        final result = await _engine.enableSync(
          host: scope.host,
          accountKey: scope.accountKey,
          calendarTitle: scope.calendarTitle,
          allowCloud: allowCloud,
        );
        _access = result.access;
        _ledger = result.ledger;
        _needsCloudContainer = result.needsCloudContainer;
        _noteMutations(result);
        return result.ledger.enabled &&
            result.access == PhoneCalendarAccess.allowed;
      } else {
        await _engine.disableSync(
          host: scope.host,
          accountKey: scope.accountKey,
        );
        _ledger = await _ledgerStore.read(
          host: scope.host,
          accountKey: scope.accountKey,
        );
        _access = await _phoneCalendar.access();
        return true;
      }
    } on PhoneCalendarNeedsCloud {
      _needsCloudContainer = true;
      return false;
    } catch (e) {
      _lastError = e;
      return false;
    } finally {
      _isSyncing = false;
      _loaded = true;
      notifyListeners();
    }
  }

  /// Runs an immediate foreground sync pass when sync is enabled.
  Future<void> syncNow() async {
    if (!isSupported) return;
    final scope = _currentScope();
    if (scope == null) return;

    _debounceTimer?.cancel();
    _isSyncing = true;
    notifyListeners();

    try {
      final result = await _engine.sync(
        host: scope.host,
        accountKey: scope.accountKey,
        calendarTitle: scope.calendarTitle,
      );
      _access = result.access;
      _ledger = result.ledger;
      _needsCloudContainer = result.needsCloudContainer;
      _lastError = null;
      _noteMutations(result);
    } catch (e) {
      _lastError = e;
    } finally {
      _isSyncing = false;
      _loaded = true;
      notifyListeners();
    }
  }

  /// Updates **Include everyone else's events** and reconciles immediately.
  Future<void> setIncludeHouseholdEvents(bool include) async {
    final scope = _currentScope();
    if (scope == null || !isSupported) return;

    _isSyncing = true;
    _lastError = null;
    notifyListeners();
    try {
      final result = await _engine.updateScope(
        host: scope.host,
        accountKey: scope.accountKey,
        includeHouseholdEvents: include,
        calendarTitle: scope.calendarTitle,
      );
      _access = result.access;
      _ledger = result.ledger;
      _noteMutations(result);
    } catch (e) {
      _lastError = e;
      rethrow;
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  /// Updates **Include my private events** and reconciles immediately.
  ///
  /// When [isCloudContainer] is true, enabling private events requires
  /// [allowCloudOptIn] to be true (confirmed by the user in the iCloud warning
  /// dialog).
  Future<void> setIncludePrivateEvents(
    bool include, {
    bool allowCloudOptIn = false,
  }) async {
    final scope = _currentScope();
    if (scope == null || !isSupported) return;
    if (include && isCloudContainer && !cloudPrivateOptIn && !allowCloudOptIn) {
      return;
    }

    _isSyncing = true;
    _lastError = null;
    notifyListeners();
    try {
      final nextCloudOptIn = isCloudContainer
          ? (include && (allowCloudOptIn || cloudPrivateOptIn))
          : false;
      final result = await _engine.updateScope(
        host: scope.host,
        accountKey: scope.accountKey,
        includePrivateEvents: include,
        cloudPrivateOptIn: nextCloudOptIn,
        calendarTitle: scope.calendarTitle,
      );
      _access = result.access;
      _ledger = result.ledger;
      _noteMutations(result);
    } catch (e) {
      _lastError = e;
      rethrow;
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  /// Confirms deleting bulk-removed phone events from Quark (soft-deleting them
  /// into Quark's 30-day **Recently deleted**).
  Future<void> confirmBulkDelete() async {
    final scope = _currentScope();
    if (scope == null || !isSupported) return;

    _isSyncing = true;
    _lastError = null;
    notifyListeners();
    try {
      final result = await _engine.confirmBulkDeleteFromQuark(
        host: scope.host,
        accountKey: scope.accountKey,
        calendarTitle: scope.calendarTitle,
      );
      _access = result.access;
      _ledger = result.ledger;
      _remoteMutationRevision++;
    } catch (e) {
      _lastError = e;
      rethrow;
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  /// Restores bulk-removed events from Quark back onto this phone's `Quark`
  /// calendar.
  Future<void> restoreBulkToPhone() async {
    final scope = _currentScope();
    if (scope == null || !isSupported) return;

    _isSyncing = true;
    _lastError = null;
    notifyListeners();
    try {
      final result = await _engine.restoreBulkRemovedToPhone(
        host: scope.host,
        accountKey: scope.accountKey,
        calendarTitle: scope.calendarTitle,
      );
      _access = result.access;
      _ledger = result.ledger;
    } catch (e) {
      _lastError = e;
      rethrow;
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  void _noteMutations(PhoneCalendarSyncResult result) {
    if (result.pushedCreates > 0 ||
        result.pushedUpdates > 0 ||
        result.pushedDeletes > 0) {
      _remoteMutationRevision++;
    }
  }

  static String _formatRelativeSync(DateTime syncedUtc, DateTime nowUtc) {
    final diff = nowUtc.difference(syncedUtc);
    if (diff.inMinutes < 1) return 'Synced just now';
    if (diff.inMinutes == 1) return 'Synced 1 minute ago';
    if (diff.inMinutes < 60) return 'Synced ${diff.inMinutes} minutes ago';
    if (diff.inHours == 1) return 'Synced 1 hour ago';
    if (diff.inHours < 24) return 'Synced ${diff.inHours} hours ago';
    if (diff.inDays == 1) return 'Synced yesterday';
    return 'Synced ${diff.inDays} days ago';
  }

  static PhoneCalendarSyncScope? _defaultScope() {
    final settings = AppSettings.instance;
    if (settings.sessionToken == null) return null;
    final host = settings.activeHost ?? apiBaseUrl;
    final username = settings.username?.trim() ?? '';
    if (host.trim().isEmpty || username.isEmpty) return null;
    final hosts = settings.hosts;
    String title = PhoneCalendarSyncConfig.defaultCalendarTitle;
    if (hosts.length > 1) {
      final activeEntry = hosts
          .where((h) => h.hostAddress == settings.activeHost)
          .firstOrNull;
      final name = activeEntry?.name.trim() ?? '';
      if (name.isNotEmpty) {
        title = '${PhoneCalendarSyncConfig.defaultCalendarTitle} — $name';
      }
    }
    return (host: host, accountKey: username, calendarTitle: title);
  }

  static Stream<FileEvent> _defaultServerEvents() {
    EventsService.instance.start();
    return EventsService.instance.events;
  }

  static ValueListenable<String?> _defaultSession() =>
      AppSettings.instance.sessionTokenNotifier;

  @override
  void dispose() {
    _debounceTimer?.cancel();
    unawaited(_serverSub?.cancel());
    unawaited(_nativeSub?.cancel());
    _lifecycle?.dispose();
    _sessionNotifier?.removeListener(_onSessionChanged);
    super.dispose();
  }
}
