import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_move.dart';
import 'package:quark/models/calendar_sync_delta.dart';
import 'package:quark/models/phone_calendar_sync_ledger.dart';
import 'package:quark/services/calendar_service.dart';
import 'package:quark/services/phone_calendar.dart';
import 'package:quark/services/phone_calendar_ledger_store.dart';
import 'package:quark/utils/calendar_recurrence.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_calendar_rrule.dart';
import 'package:quark/utils/phone_calendar_sync_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Injectable remote calendar API surface consumed by
/// [PhoneCalendarSyncEngine], defaulting to [CalendarService] (#5484).
class PhoneCalendarRemoteApi {
  /// Creates an API adapter with overridable callbacks for unit testing.
  const PhoneCalendarRemoteApi({
    this.fetchSyncDelta = CalendarService.fetchSyncDelta,
    this.createEvent = CalendarService.createSyncedEvent,
    this.updateEvent = CalendarService.updateSyncedEvent,
    this.deleteEvent = CalendarService.deleteEvent,
    this.updateOccurrence = CalendarService.updateSyncedEventOccurrence,
    this.deleteOccurrence = CalendarService.deleteEventOccurrence,
    this.restoreEvent = CalendarService.restoreEvent,
  });

  /// Fetches full or incremental sync deltas from `GET /api/v0/calendar/sync`.
  final Future<CalendarSyncDelta> Function({
    String? cursor,
    int? sinceSyncVersion,
    bool includeEveryone,
    bool includePrivate,
  })
  fetchSyncDelta;

  /// Creates an event on Quark with optional `clientUid` idempotency.
  final Future<CalendarEvent> Function(CalendarEvent event, {String? clientUid})
  createEvent;

  /// Updates an event on Quark with optional `expectedSyncVersion`.
  final Future<CalendarEvent> Function(
    CalendarEvent event, {
    int? expectedSyncVersion,
  })
  updateEvent;

  /// Soft-deletes an event on Quark with optional `expectedSyncVersion`.
  final Future<void> Function(int id, {int? expectedSyncVersion}) deleteEvent;

  /// Updates a single occurrence (or following occurrences) of a repeating
  /// series on Quark.
  final Future<CalendarOccurrenceChange> Function({
    required int id,
    required CalendarSeriesScope scope,
    required DateTime occurrenceStart,
    required CalendarEvent replacement,
    bool occurrenceAllDay,
    int? expectedSyncVersion,
  })
  updateOccurrence;

  /// Soft-deletes a single occurrence (or following occurrences) of a repeating
  /// series on Quark.
  final Future<CalendarOccurrenceChange> Function({
    required int id,
    required CalendarSeriesScope scope,
    required DateTime occurrenceStart,
    bool occurrenceAllDay,
    int? expectedSyncVersion,
  })
  deleteOccurrence;

  /// Restores a soft-deleted event on Quark (`POST /calendar/events/:id/restore`).
  final Future<CalendarEvent> Function(int id) restoreEvent;
}

/// Summary returned by one [PhoneCalendarSyncEngine] pass (#5484).
@immutable
class PhoneCalendarSyncResult {
  /// Creates a sync pass result.
  const PhoneCalendarSyncResult({
    required this.ledger,
    this.access = PhoneCalendarAccess.allowed,
    this.containerRecreated = false,
    this.needsCloudContainer = false,
    this.pushedCreates = 0,
    this.pushedUpdates = 0,
    this.pushedDeletes = 0,
    this.pulledCreates = 0,
    this.pulledUpdates = 0,
    this.pulledDeletes = 0,
    this.conflictCopiesCreated = 0,
    this.bulkRemovalTripped = false,
  });

  /// The persisted ledger at the end of the pass.
  final PhoneCalendarSyncLedger ledger;

  /// Current phone calendar permission level observed during the pass.
  final PhoneCalendarAccess access;

  /// True when the native Quark calendar container was missing while enabled
  /// and was recreated and re-hydrated from Quark.
  final bool containerRecreated;

  /// True when iOS refused local calendar creation because the phone keeps all
  /// calendars in iCloud and cloud creation was not yet allowed.
  final bool needsCloudContainer;

  final int pushedCreates;
  final int pushedUpdates;
  final int pushedDeletes;
  final int pulledCreates;
  final int pulledUpdates;
  final int pulledDeletes;

  /// Number of `"<title> (Conflict copy)"` events created during this pass.
  final int conflictCopiesCreated;

  /// True when the bulk-wipe circuit breaker tripped during this pass.
  final bool bulkRemovalTripped;

  /// Active pending bulk removal waiting for user resolution, if any.
  PendingBulkRemoval? get pendingBulkRemoval => ledger.pendingBulkRemoval;

  /// True when sync is enabled, permission is granted, and no cloud opt-in or
  /// bulk removal prompt is blocking normal sync.
  bool get isHealthy =>
      ledger.enabled &&
      access == PhoneCalendarAccess.allowed &&
      !needsCloudContainer;
}

/// Pure-Dart three-way sync engine reconciling Quark's household calendar with
/// the phone's dedicated `Quark` calendar container (#4890, #5484).
class PhoneCalendarSyncEngine {
  /// Creates a sync engine over injectable [phoneCalendar], [ledgerStore], and
  /// [remote] dependencies.
  PhoneCalendarSyncEngine({
    PhoneCalendar? phoneCalendar,
    PhoneCalendarLedgerStore? ledgerStore,
    this.remote = const PhoneCalendarRemoteApi(),
    DateTime Function()? clock,
    String Function()? generateUid,
  }) : phoneCalendar = phoneCalendar ?? PhoneCalendar.platform,
       ledgerStore = ledgerStore ?? PhoneCalendarLedgerStore.platform,
       clock = clock ?? DateTime.now,
       _generateUid = generateUid ?? _randomHexUid;

  static final math.Random _secureRandom = math.Random.secure();

  static String _randomHexUid() {
    final bytes = [for (var i = 0; i < 16; i++) _secureRandom.nextInt(256)];
    return [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();
  }

  /// Native phone calendar bridge.
  final PhoneCalendar phoneCalendar;

  /// Per-`(host, accountKey)` local ledger store.
  final PhoneCalendarLedgerStore ledgerStore;

  /// Quark calendar HTTP adapter.
  final PhoneCalendarRemoteApi remote;

  /// Clock used for sync window calculation and timestamps.
  final DateTime Function() clock;

  final String Function() _generateUid;

  /// Per-scope mutex so overlapping triggers for the same `(host, accountKey)`
  /// run sequentially rather than racing each other.
  final Map<String, Future<void>> _locks = {};

  Future<T> _withScopeLock<T>(
    String host,
    String accountKey,
    Future<T> Function() action,
  ) {
    final key = phoneCalendarScopeStorageId(host: host, accountKey: accountKey);
    final previous = _locks[key] ?? Future<void>.value();
    final completer = Completer<T>();
    final current = previous.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _locks[key] = current.whenComplete(() {
      if (identical(_locks[key], current)) {
        _locks.remove(key);
      }
    });
    return completer.future;
  }

  /// Enables phone calendar sync for `(host, accountKey)`, ensuring the native
  /// container exists (throwing [PhoneCalendarNeedsCloud] if iOS requires
  /// iCloud and [allowCloud] is false) and running the initial sync pass.
  Future<PhoneCalendarSyncResult> enableSync({
    required String host,
    required String accountKey,
    String calendarTitle = PhoneCalendarSyncConfig.defaultCalendarTitle,
    bool allowCloud = false,
    bool? includeHouseholdEvents,
    bool? includePrivateEvents,
    bool? cloudPrivateOptIn,
  }) async {
    if (!phoneCalendar.isSupported) {
      final ledger = await ledgerStore.read(host: host, accountKey: accountKey);
      return PhoneCalendarSyncResult(
        ledger: ledger,
        access: PhoneCalendarAccess.denied,
      );
    }
    var access = await phoneCalendar.access();
    if (access == PhoneCalendarAccess.notAsked) {
      access = await phoneCalendar.requestAccess();
    }
    if (access != PhoneCalendarAccess.allowed) {
      final ledger = await ledgerStore.read(host: host, accountKey: accountKey);
      return PhoneCalendarSyncResult(ledger: ledger, access: access);
    }

    final existing = await ledgerStore.read(host: host, accountKey: accountKey);
    PhoneCalendarRef? ref = existing.containerId == null
        ? null
        : await phoneCalendar.calendar(existing.containerId!);
    ref ??= await phoneCalendar.createCalendar(
      title: calendarTitle,
      allowCloud: allowCloud || existing.isCloudContainer,
    );
    final isCloud = ref.store == PhoneCalendarStore.cloud;
    final optIn = cloudPrivateOptIn ?? existing.cloudPrivateOptIn;
    final nextLedger = PhoneCalendarSyncLedger(
      host: existing.normalizedHost,
      accountKey: existing.accountKey,
      enabled: true,
      containerId: ref.id,
      containerAccountType: isCloud ? 'cloud' : 'local',
      containerAccountName: calendarTitle,
      isCloudContainer: isCloud,
      includeHouseholdEvents:
          includeHouseholdEvents ?? existing.includeHouseholdEvents,
      includePrivateEvents:
          includePrivateEvents ??
          (existing.containerId == null
              ? (isCloud ? false : true)
              : existing.includePrivateEvents),
      cloudPrivateOptIn: isCloud ? optIn : false,
      sinceCursor: existing.containerId == ref.id ? existing.sinceCursor : null,
      lastSyncVersion: existing.containerId == ref.id
          ? existing.lastSyncVersion
          : 0,
      lastSyncedAt: existing.lastSyncedAt,
      entries: existing.containerId == ref.id ? existing.entries : const [],
    );
    await ledgerStore.write(nextLedger);
    return sync(
      host: host,
      accountKey: accountKey,
      calendarTitle: calendarTitle,
      allowCloud: isCloud || allowCloud,
    );
  }

  /// Turns off phone calendar sync for `(host, accountKey)`, deleting the
  /// dedicated native Quark calendar container from the phone (without deleting
  /// anything on Quark) and wiping the per-account ledger (#5484).
  Future<void> disableSync({
    required String host,
    required String accountKey,
  }) => _withScopeLock(host, accountKey, () async {
    final ledger = await ledgerStore.read(host: host, accountKey: accountKey);
    final containerId = ledger.containerId;
    if (containerId != null &&
        containerId.isNotEmpty &&
        phoneCalendar.isSupported) {
      try {
        await phoneCalendar.deleteCalendar(containerId);
      } catch (e) {
        debugPrint(
          '[phone_calendar_sync_engine.dart] Failed to delete container: $e',
        );
      }
    }
    await ledgerStore.wipe(host: host, accountKey: accountKey);
  });

  /// Wipes local sync state and native calendar container on sign-out or
  /// account removal (#5484).
  Future<void> wipeOnSignOut({
    required String host,
    required String accountKey,
  }) => disableSync(host: host, accountKey: accountKey);

  /// Updates scope preferences for `(host, accountKey)` and immediately
  /// reconciles when sync is enabled so newly excluded events are removed from
  /// the phone without deleting them from Quark (#5484).
  Future<PhoneCalendarSyncResult> updateScope({
    required String host,
    required String accountKey,
    bool? includeHouseholdEvents,
    bool? includePrivateEvents,
    bool? cloudPrivateOptIn,
    String calendarTitle = PhoneCalendarSyncConfig.defaultCalendarTitle,
  }) async {
    final current = await ledgerStore.read(host: host, accountKey: accountKey);
    final updated = current.copyWith(
      includeHouseholdEvents: includeHouseholdEvents,
      includePrivateEvents: includePrivateEvents,
      cloudPrivateOptIn: cloudPrivateOptIn,
    );
    await ledgerStore.write(updated);
    if (!updated.enabled) {
      return PhoneCalendarSyncResult(ledger: updated);
    }
    return sync(
      host: host,
      accountKey: accountKey,
      calendarTitle: calendarTitle,
    );
  }

  /// Confirms a paused bulk removal by soft-deleting the held-back events on
  /// Quark (respecting edit-beats-delete if Quark edited any in the meantime)
  /// and clearing [PendingBulkRemoval] (#5484).
  Future<PhoneCalendarSyncResult> confirmBulkDeleteFromQuark({
    required String host,
    required String accountKey,
    String calendarTitle = PhoneCalendarSyncConfig.defaultCalendarTitle,
  }) async {
    await _withScopeLock(host, accountKey, () async {
      final ledger = await ledgerStore.read(host: host, accountKey: accountKey);
      final pending = ledger.pendingBulkRemoval;
      if (pending == null) return;

      final nextEntries = Map<int, PhoneCalendarLedgerEntry>.from(
        ledger.entriesByQuarkId,
      );
      final containerId = ledger.containerId;
      final ackIds = <String>[];

      for (final item in pending.items) {
        try {
          await remote.deleteEvent(
            item.quarkId,
            expectedSyncVersion: item.syncVersion,
          );
          nextEntries.remove(item.quarkId);
          if (item.nativeEventId.isNotEmpty) ackIds.add(item.nativeEventId);
        } on CalendarSyncConflictException catch (conflict) {
          // Quark edited while bulk removal was paused: edit beats delete!
          final live = conflict.currentEvent;
          if (live != null &&
              containerId != null &&
              phoneCalendar.isSupported) {
            if (item.nativeEventId.isNotEmpty) {
              await phoneCalendar.acknowledge(containerId, [
                item.nativeEventId,
              ]);
            }
            final savedEntry = await _saveQuarkEventToPhone(
              containerId: containerId,
              event: live,
              nowUtc: clock().toUtc(),
            );
            nextEntries[live.id] = savedEntry;
          } else {
            nextEntries.remove(item.quarkId);
          }
        } on ApiException catch (e) {
          if (e.statusCode == 404) {
            nextEntries.remove(item.quarkId);
            if (item.nativeEventId.isNotEmpty) ackIds.add(item.nativeEventId);
          } else {
            rethrow;
          }
        }
      }

      if (ackIds.isNotEmpty &&
          containerId != null &&
          phoneCalendar.isSupported) {
        await phoneCalendar.acknowledge(containerId, ackIds);
      }

      await ledgerStore.write(
        ledger.copyWith(
          clearPendingBulkRemoval: true,
          entries: nextEntries.values,
        ),
      );
    });

    return sync(
      host: host,
      accountKey: accountKey,
      calendarTitle: calendarTitle,
    );
  }

  /// Resolves a paused bulk removal by restoring all held-back events from
  /// Quark back onto the phone's `Quark` calendar without deleting anything
  /// from Quark (#5484).
  Future<PhoneCalendarSyncResult> restoreBulkRemovedToPhone({
    required String host,
    required String accountKey,
    String calendarTitle = PhoneCalendarSyncConfig.defaultCalendarTitle,
  }) => _withScopeLock(host, accountKey, () async {
    var ledger = await ledgerStore.read(host: host, accountKey: accountKey);
    final pending = ledger.pendingBulkRemoval;
    if (pending == null) {
      return PhoneCalendarSyncResult(ledger: ledger);
    }
    if (!phoneCalendar.isSupported) {
      return PhoneCalendarSyncResult(
        ledger: ledger,
        access: PhoneCalendarAccess.denied,
      );
    }
    final access = await phoneCalendar.access();
    if (access != PhoneCalendarAccess.allowed) {
      return PhoneCalendarSyncResult(ledger: ledger, access: access);
    }

    PhoneCalendarRef? ref = ledger.containerId == null
        ? null
        : await phoneCalendar.calendar(ledger.containerId!);
    ref ??= await phoneCalendar.createCalendar(
      title: calendarTitle,
      allowCloud: ledger.isCloudContainer,
    );
    final isCloud = ref.store == PhoneCalendarStore.cloud;
    if (ref.id != ledger.containerId || isCloud != ledger.isCloudContainer) {
      ledger = ledger.copyWith(
        containerId: ref.id,
        isCloudContainer: isCloud,
        containerAccountType: isCloud ? 'cloud' : 'local',
      );
    }

    final includeEveryone = ledger.includeHouseholdEvents;
    final includePrivate = ledger.effectiveIncludePrivateEvents;
    final snapshotDelta = await remote.fetchSyncDelta(
      cursor: null,
      includeEveryone: includeEveryone,
      includePrivate: includePrivate,
    );
    final liveById = {
      for (final e in snapshotDelta.events)
        if (!e.readOnly && _matchesLocalScope(e, ledger)) e.id: e,
    };

    final nowUtc = clock().toUtc();
    final nextEntries = Map<int, PhoneCalendarLedgerEntry>.from(
      ledger.entriesByQuarkId,
    );
    var restoredCount = 0;
    var maxVersion = ledger.lastSyncVersion;
    for (final e in snapshotDelta.events) {
      if (e.syncVersion > maxVersion) maxVersion = e.syncVersion;
    }

    final oldIdsToAck = [
      for (final item in pending.items)
        if (item.nativeEventId.isNotEmpty) item.nativeEventId,
    ];
    if (oldIdsToAck.isNotEmpty) {
      await phoneCalendar.acknowledge(ref.id, oldIdsToAck);
    }

    for (final item in pending.items) {
      final live = liveById[item.quarkId];
      if (live == null || !_overlapsActiveWindow(live, nowUtc)) {
        nextEntries.remove(item.quarkId);
        continue;
      }
      final savedEntry = await _saveQuarkEventToPhone(
        containerId: ref.id,
        event: live,
        nowUtc: nowUtc,
      );
      nextEntries[live.id] = savedEntry;
      restoredCount++;
    }

    final savedLedger = ledger.copyWith(
      sinceCursor: snapshotDelta.cursor,
      lastSyncVersion: maxVersion,
      lastSyncedAt: nowUtc,
      clearPendingBulkRemoval: true,
      entries: nextEntries.values,
    );
    await ledgerStore.write(savedLedger);
    return PhoneCalendarSyncResult(
      ledger: savedLedger,
      access: access,
      pulledCreates: restoredCount,
    );
  });

  /// Executes one full three-way sync pass for `(host, accountKey)` (#5484).
  Future<PhoneCalendarSyncResult> sync({
    required String host,
    required String accountKey,
    String calendarTitle = PhoneCalendarSyncConfig.defaultCalendarTitle,
    bool allowCloud = false,
  }) => _withScopeLock(host, accountKey, () async {
    var ledger = await ledgerStore.read(host: host, accountKey: accountKey);
    if (!ledger.enabled) {
      return PhoneCalendarSyncResult(ledger: ledger);
    }
    if (!phoneCalendar.isSupported) {
      return PhoneCalendarSyncResult(
        ledger: ledger,
        access: PhoneCalendarAccess.denied,
      );
    }
    final access = await phoneCalendar.access();
    if (access != PhoneCalendarAccess.allowed) {
      return PhoneCalendarSyncResult(ledger: ledger, access: access);
    }

    // 1. Ensure container exists; if missing while enabled, recreate and
    //    re-hydrate from Quark rather than treating missing container as a user
    //    deletion.
    PhoneCalendarRef? ref = ledger.containerId == null
        ? null
        : await phoneCalendar.calendar(ledger.containerId!);
    var containerRecreated = false;
    if (ref == null) {
      final hadPriorContainer = ledger.containerId != null;
      try {
        ref = await phoneCalendar.createCalendar(
          title: calendarTitle,
          allowCloud: ledger.isCloudContainer || allowCloud,
        );
      } on PhoneCalendarNeedsCloud {
        return PhoneCalendarSyncResult(
          ledger: ledger,
          access: access,
          needsCloudContainer: true,
        );
      }
      containerRecreated = hadPriorContainer;
      final isCloud = ref.store == PhoneCalendarStore.cloud;
      ledger = ledger.copyWith(
        containerId: ref.id,
        isCloudContainer: isCloud,
        containerAccountType: isCloud ? 'cloud' : 'local',
        containerAccountName: calendarTitle,
        clearCursor: true,
        clearPendingBulkRemoval: true,
        entries: const [],
      );
    } else {
      final isCloud = ref.store == PhoneCalendarStore.cloud;
      if (isCloud != ledger.isCloudContainer) {
        ledger = ledger.copyWith(
          isCloudContainer: isCloud,
          containerAccountType: isCloud ? 'cloud' : 'local',
        );
      }
    }

    final containerId = ref.id;
    final nowUtc = clock().toUtc();
    final (windowStart, windowEnd) = _activeWindow(nowUtc);
    final includeEveryone = ledger.includeHouseholdEvents;
    final includePrivate = ledger.effectiveIncludePrivateEvents;

    // 2. Read native phone events and Quark sync delta.
    final nativeAll = await phoneCalendar.events(
      containerId,
      from: windowStart,
      to: windowEnd,
    );
    final nativeMastersById = <String, PhoneCalendarEvent>{};
    final unmappedNativeMasters = <PhoneCalendarEvent>[];
    final nativeExceptions = <PhoneCalendarEvent>[];

    for (final e in nativeAll) {
      if (e.originalId != null && e.originalStart != null) {
        nativeExceptions.add(e);
      } else if (e.id != null && e.id!.isNotEmpty) {
        nativeMastersById[e.id!] = e;
      } else if (!e.deleted) {
        unmappedNativeMasters.add(e);
      }
    }

    final delta = await remote.fetchSyncDelta(
      cursor: ledger.sinceCursor,
      includeEveryone: includeEveryone,
      includePrivate: includePrivate,
    );

    var maxSyncVersion = ledger.lastSyncVersion;
    for (final e in delta.events) {
      if (e.syncVersion > maxSyncVersion) maxSyncVersion = e.syncVersion;
    }

    final serverEventsById = <int, CalendarEvent>{};
    final scopeExcludedIds = <int>{};
    for (final e in delta.events) {
      if (e.readOnly || !_matchesLocalScope(e, ledger)) {
        scopeExcludedIds.add(e.id);
      } else {
        serverEventsById[e.id] = e;
      }
    }

    final serverDeletedIds = <int>{};
    if (ledger.sinceCursor != null) {
      if (delta.reset) {
        for (final entry in ledger.entriesByQuarkId.values) {
          if (serverEventsById.containsKey(entry.quarkId)) continue;
          if (_isScopeFilteredEntry(entry, ledger) ||
              scopeExcludedIds.contains(entry.quarkId)) {
            scopeExcludedIds.add(entry.quarkId);
          } else {
            serverDeletedIds.add(entry.quarkId);
          }
        }
      } else {
        for (final removedId in delta.removedIds) {
          final existing = ledger.entriesByQuarkId[removedId];
          if (existing != null && _isScopeFilteredEntry(existing, ledger)) {
            scopeExcludedIds.add(removedId);
          } else {
            serverDeletedIds.add(removedId);
          }
        }
      }
    } else {
      // Initial sync or post-reset without cursor: still purge any mapped entry
      // that fell out of scope locally.
      for (final entry in ledger.entriesByQuarkId.values) {
        if (_isScopeFilteredEntry(entry, ledger)) {
          scopeExcludedIds.add(entry.quarkId);
        }
      }
    }

    final nextEntries = Map<int, PhoneCalendarLedgerEntry>.from(
      ledger.entriesByQuarkId,
    );
    final ackIds = <String>{};
    final skippedNative = <PhoneCalendarSkippedEvent>[];
    final handledNativeIds = <String>{};

    var pushedCreates = 0;
    var pushedUpdates = 0;
    var pushedDeletes = 0;
    var pulledCreates = 0;
    var pulledUpdates = 0;
    var pulledDeletes = 0;
    var conflictCopiesCreated = 0;
    var bulkRemovalTripped = false;

    // 3. Reconcile any existing pendingBulkRemoval items against server changes
    //    first, and keep remaining pending items protected.
    var activePending = ledger.pendingBulkRemoval;
    if (activePending != null) {
      final keptPending = <PendingBulkRemovedItem>[];
      for (final item in activePending.items) {
        if (scopeExcludedIds.contains(item.quarkId) ||
            serverDeletedIds.contains(item.quarkId)) {
          nextEntries.remove(item.quarkId);
          if (item.nativeEventId.isNotEmpty) ackIds.add(item.nativeEventId);
          continue;
        }
        final entry = ledger.entriesByQuarkId[item.quarkId];
        final serverEvent = serverEventsById[item.quarkId];
        if (entry != null &&
            serverEvent != null &&
            _hasServerChanged(entry, serverEvent)) {
          // Quark edited while paused -> edit beats delete!
          if (item.nativeEventId.isNotEmpty) {
            await phoneCalendar.acknowledge(containerId, [item.nativeEventId]);
          }
          final savedEntry = await _saveQuarkEventToPhone(
            containerId: containerId,
            event: serverEvent,
            nowUtc: nowUtc,
          );
          nextEntries[serverEvent.id] = savedEntry;
          handledNativeIds.add(savedEntry.nativeEventId);
          pulledCreates++;
          continue;
        }
        keptPending.add(item);
      }
      activePending = keptPending.isEmpty
          ? null
          : PendingBulkRemoval(
              detectedAt: activePending.detectedAt,
              items: keptPending,
            );
    }
    final protectedBulkIds = activePending?.quarkIds ?? const <int>{};

    // 4. Pre-scan mapped entries for phone-only disappears to enforce the
    //    bulk-wipe circuit breaker (> 5 AND >= 50% while container exists).
    final phoneOnlyDeleteCandidates = <PhoneCalendarLedgerEntry>[];
    var activeMappedDenominator = 0;

    for (final entry in ledger.entries) {
      if (protectedBulkIds.contains(entry.quarkId)) continue;
      if (scopeExcludedIds.contains(entry.quarkId) ||
          serverDeletedIds.contains(entry.quarkId)) {
        continue;
      }
      final native = nativeMastersById[entry.nativeEventId];
      final agedOut =
          native == null &&
          entry.snapshot != null &&
          !_snapshotOverlapsWindow(entry.snapshot!, windowStart, windowEnd);
      if (agedOut) continue;

      activeMappedDenominator++;
      final serverEvent = serverEventsById[entry.quarkId];
      final serverEdited =
          serverEvent != null && _hasServerChanged(entry, serverEvent);
      final phoneGone = native == null || native.deleted;
      if (phoneGone && !serverEdited) {
        phoneOnlyDeleteCandidates.add(entry);
      }
    }

    final newlyBlockedDeleteIds = <int>{};
    if (!containerRecreated &&
        phoneOnlyDeleteCandidates.length >=
            PhoneCalendarSyncConfig.bulkRemovalMinCount &&
        activeMappedDenominator > 0 &&
        (phoneOnlyDeleteCandidates.length / activeMappedDenominator) >=
            PhoneCalendarSyncConfig.bulkRemovalMinFraction) {
      bulkRemovalTripped = true;
      for (final entry in phoneOnlyDeleteCandidates) {
        newlyBlockedDeleteIds.add(entry.quarkId);
      }
      activePending = PendingBulkRemoval(
        detectedAt: nowUtc,
        items: [
          ...?activePending?.items,
          for (final entry in phoneOnlyDeleteCandidates)
            PendingBulkRemovedItem(
              quarkId: entry.quarkId,
              nativeEventId: entry.nativeEventId,
              syncVersion:
                  serverEventsById[entry.quarkId]?.syncVersion ??
                  entry.syncVersion,
              lastTitle: entry.lastTitle,
              isPrivate: entry.isPrivate,
            ),
        ],
      );
    }

    // 5. Process all existing mapped entries (3-way reconcile).
    final exceptionsByOriginalId = <String, List<PhoneCalendarEvent>>{};
    for (final ex in nativeExceptions) {
      exceptionsByOriginalId.putIfAbsent(ex.originalId!, () => []).add(ex);
    }

    for (final entry in ledger.entries) {
      handledNativeIds.add(entry.nativeEventId);
      if (protectedBulkIds.contains(entry.quarkId) ||
          newlyBlockedDeleteIds.contains(entry.quarkId)) {
        continue;
      }

      final native = nativeMastersById[entry.nativeEventId];

      // 5a. Scope-filtered out (e.g. private sync turned off, household toggle
      //     turned off, or event became private on Quark while private sync is
      //     off): remove from phone, NEVER delete from Quark.
      if (scopeExcludedIds.contains(entry.quarkId) ||
          _isScopeFilteredEntry(entry, ledger)) {
        if (native != null && !native.deleted) {
          await phoneCalendar.deleteEvent(containerId, native);
          pulledDeletes++;
        }
        if (native != null && native.id != null) {
          ackIds.add(native.id!);
        }
        nextEntries.remove(entry.quarkId);
        continue;
      }

      final serverEvent = serverEventsById[entry.quarkId];
      final serverDeleted = serverDeletedIds.contains(entry.quarkId);
      final serverEdited =
          !serverDeleted &&
          serverEvent != null &&
          _hasServerChanged(entry, serverEvent);

      // Aged out of the [now - 90d, now + 365d) window on iOS without deletion.
      if (native == null &&
          entry.snapshot != null &&
          !_snapshotOverlapsWindow(entry.snapshot!, windowStart, windowEnd)) {
        if (serverDeleted) {
          nextEntries.remove(entry.quarkId);
        } else if (serverEvent != null) {
          nextEntries[entry.quarkId] = entry.copyWith(
            syncVersion: serverEvent.syncVersion,
            isPrivate: serverEvent.isPrivate,
            lastTitle: serverEvent.title,
          );
        }
        continue;
      }

      final phoneDeleted = native == null || native.deleted;
      final seriesExceptions =
          exceptionsByOriginalId[entry.nativeEventId] ?? const [];

      if (phoneDeleted) {
        if (serverDeleted) {
          // Both deleted -> clean up ledger & phone tombstone.
          if (native?.id != null) ackIds.add(native!.id!);
          nextEntries.remove(entry.quarkId);
        } else if (serverEdited) {
          // Quark edited + Phone deleted -> Edit beats delete! Keep Quark's
          // edited event on both sides.
          if (native?.id != null) {
            await phoneCalendar.acknowledge(containerId, [native!.id!]);
          }
          final recreated = await _saveQuarkEventToPhone(
            containerId: containerId,
            event: serverEvent,
            nowUtc: nowUtc,
          );
          nextEntries[serverEvent.id] = recreated;
          handledNativeIds.add(recreated.nativeEventId);
          pulledUpdates++;
        } else {
          // Phone-only delete -> soft-delete on Quark.
          try {
            await remote.deleteEvent(
              entry.quarkId,
              expectedSyncVersion: entry.syncVersion,
            );
            if (native?.id != null) ackIds.add(native!.id!);
            nextEntries.remove(entry.quarkId);
            pushedDeletes++;
          } on CalendarSyncConflictException catch (conflict) {
            // Concurrent Quark edit won -> edit beats delete!
            final live = conflict.currentEvent;
            if (live != null) {
              if (live.syncVersion > maxSyncVersion) {
                maxSyncVersion = live.syncVersion;
              }
              if (native?.id != null) {
                await phoneCalendar.acknowledge(containerId, [native!.id!]);
              }
              final recreated = await _saveQuarkEventToPhone(
                containerId: containerId,
                event: live,
                nowUtc: nowUtc,
              );
              nextEntries[live.id] = recreated;
              handledNativeIds.add(recreated.nativeEventId);
              pulledUpdates++;
            }
          } on ApiException catch (e) {
            if (e.statusCode == 404) {
              if (native?.id != null) ackIds.add(native!.id!);
              nextEntries.remove(entry.quarkId);
            } else {
              rethrow;
            }
          }
        }
        continue;
      }

      // Native event is present and live.
      final mappedNative = _interpretPhoneEvent(
        native,
        base: entry.snapshot,
        windowStart: windowStart,
        windowEnd: windowEnd,
        detachedOccurrenceStarts: [
          for (final ex in seriesExceptions)
            if (!ex.canceled && !ex.deleted && ex.originalStart != null)
              ex.originalStart!.toUtc(),
        ],
      );

      if (!mappedNative.supported) {
        skippedNative.add(
          PhoneCalendarSkippedEvent(
            nativeEventId: native.id ?? entry.nativeEventId,
            title: native.title,
            start: native.start.toUtc(),
            allDay: native.allDay,
          ),
        );
        if (serverEdited) {
          // Server edited into a supported rule: keep server's valid version.
          final saved = await _saveQuarkEventToPhone(
            containerId: containerId,
            event: serverEvent,
            nativeId: entry.nativeEventId,
            existingProjectedYear: entry.snapshot?.projectedStartYear,
            nowUtc: nowUtc,
          );
          nextEntries[serverEvent.id] = saved;
          pulledUpdates++;
        }
        continue;
      }

      final currentNativeFp = _fingerprintSnapshot(mappedNative.snapshot);
      final phoneEdited = currentNativeFp != entry.nativeFingerprint;

      if (serverDeleted) {
        if (!phoneEdited) {
          // Server-only delete -> remove from phone.
          await phoneCalendar.deleteEvent(containerId, native);
          if (native.id != null) ackIds.add(native.id!);
          nextEntries.remove(entry.quarkId);
          pulledDeletes++;
        } else {
          // Phone edited + Quark soft-deleted -> Edit beats delete!
          final restoredAndSaved = await _restoreAndApplyPhoneEdit(
            entry: entry,
            phoneSnapshot: mappedNative.snapshot,
            ledger: ledger,
          );
          if (restoredAndSaved.syncVersion > maxSyncVersion) {
            maxSyncVersion = restoredAndSaved.syncVersion;
          }
          // Ensure phone copy reflects normalized restored event & syncId.
          final savedEntry = await _saveQuarkEventToPhone(
            containerId: containerId,
            event: restoredAndSaved,
            nativeId: restoredAndSaved.id == entry.quarkId
                ? entry.nativeEventId
                : native.id,
            existingProjectedYear: entry.snapshot?.projectedStartYear,
            nowUtc: nowUtc,
            clientUid: entry.clientUid,
          );
          nextEntries.remove(entry.quarkId);
          nextEntries[restoredAndSaved.id] = savedEntry;
          pushedUpdates++;
        }
        continue;
      }

      if (!serverEdited && !phoneEdited) {
        // Neither changed synced fields. Update syncVersion / Quark metadata if
        // server sent a metadata-only bump, and clear Android dirty flag.
        if (native.dirty && native.id != null) {
          ackIds.add(native.id!);
        }
        if (serverEvent != null &&
            serverEvent.syncVersion != entry.syncVersion) {
          final snap = PhoneCalendarSyncSnapshot.fromCalendarEvent(
            serverEvent,
            projectedStartYear: entry.snapshot?.projectedStartYear,
          );
          nextEntries[entry.quarkId] = entry.copyWith(
            syncVersion: serverEvent.syncVersion,
            remoteFingerprint: _fingerprintSnapshot(snap),
            isPrivate: serverEvent.isPrivate,
            lastTitle: serverEvent.title,
            snapshot: snap,
          );
        }
        continue;
      }

      if (serverEdited && !phoneEdited) {
        // Server-only edit -> update native event (or remove if moved outside
        // active window).
        if (!_overlapsActiveWindow(serverEvent, nowUtc)) {
          await phoneCalendar.deleteEvent(containerId, native);
          if (native.id != null) ackIds.add(native.id!);
          nextEntries.remove(entry.quarkId);
          pulledDeletes++;
        } else {
          final updatedEntry = await _saveQuarkEventToPhone(
            containerId: containerId,
            event: serverEvent,
            nativeId: entry.nativeEventId,
            existingProjectedYear: entry.snapshot?.projectedStartYear,
            nowUtc: nowUtc,
            clientUid: entry.clientUid,
          );
          nextEntries[serverEvent.id] = updatedEntry;
          pulledUpdates++;
        }
        continue;
      }

      if (!serverEdited && phoneEdited) {
        // Phone-only edit -> push to Quark with expectedSyncVersion, retrying
        // cleanly via 3-way conflict resolution if server returns 409!
        final baseEvent =
            serverEvent ??
            entry.snapshot?.toCalendarEvent(
              id: entry.quarkId,
              syncVersion: entry.syncVersion,
            );
        final candidate = _applySnapshotToEvent(
          baseEvent: baseEvent,
          phoneSnapshot: mappedNative.snapshot,
          id: entry.quarkId,
        );
        try {
          final saved = await remote.updateEvent(
            candidate,
            expectedSyncVersion: entry.syncVersion,
          );
          if (saved.syncVersion > maxSyncVersion) {
            maxSyncVersion = saved.syncVersion;
          }
          if (native.id != null) ackIds.add(native.id!);
          final savedSnap = PhoneCalendarSyncSnapshot.fromCalendarEvent(
            saved,
            projectedStartYear: mappedNative.snapshot.projectedStartYear,
          );
          final fp = _fingerprintSnapshot(savedSnap);
          nextEntries[saved.id] = entry.copyWith(
            syncVersion: saved.syncVersion,
            remoteFingerprint: fp,
            nativeFingerprint: currentNativeFp,
            isPrivate: saved.isPrivate,
            lastTitle: saved.title,
            nativeModifiedAt: native.modified,
            snapshot: savedSnap,
          );
          pushedUpdates++;
        } on CalendarSyncConflictException catch (conflict) {
          final liveServer = await _resolveConflictEvent(
            conflict,
            quarkId: entry.quarkId,
            ledger: ledger,
          );
          if (liveServer == null) {
            // Event vanished concurrently on Quark -> edit beats delete!
            final recreated = await _restoreAndApplyPhoneEdit(
              entry: entry,
              phoneSnapshot: mappedNative.snapshot,
              ledger: ledger,
            );
            if (recreated.syncVersion > maxSyncVersion) {
              maxSyncVersion = recreated.syncVersion;
            }
            final savedEntry = await _saveQuarkEventToPhone(
              containerId: containerId,
              event: recreated,
              nativeId: entry.nativeEventId,
              existingProjectedYear: mappedNative.snapshot.projectedStartYear,
              nowUtc: nowUtc,
              clientUid: entry.clientUid,
            );
            nextEntries.remove(entry.quarkId);
            nextEntries[recreated.id] = savedEntry;
            pushedUpdates++;
          } else {
            final outcome = await _resolveBothEdited(
              containerId: containerId,
              entry: entry,
              serverEvent: liveServer,
              nativeEvent: native,
              phoneSnapshot: mappedNative.snapshot,
              ledger: ledger,
              nowUtc: nowUtc,
            );
            for (final e in outcome.entries) {
              nextEntries[e.quarkId] = e;
              handledNativeIds.add(e.nativeEventId);
              if (e.syncVersion > maxSyncVersion) {
                maxSyncVersion = e.syncVersion;
              }
            }
            conflictCopiesCreated += outcome.conflictCopiesCreated;
            if (outcome.pushedUpdate) pushedUpdates++;
            if (outcome.pulledUpdate) pulledUpdates++;
            if (outcome.conflictCopiesCreated > 0) pushedCreates++;
          }
        }
        continue;
      }

      // Both edited!
      if (serverEdited && phoneEdited) {
        final outcome = await _resolveBothEdited(
          containerId: containerId,
          entry: entry,
          serverEvent: serverEvent,
          nativeEvent: native,
          phoneSnapshot: mappedNative.snapshot,
          ledger: ledger,
          nowUtc: nowUtc,
        );
        for (final e in outcome.entries) {
          nextEntries[e.quarkId] = e;
          handledNativeIds.add(e.nativeEventId);
          if (e.syncVersion > maxSyncVersion) {
            maxSyncVersion = e.syncVersion;
          }
        }
        conflictCopiesCreated += outcome.conflictCopiesCreated;
        if (outcome.pushedUpdate) pushedUpdates++;
        if (outcome.pulledUpdate) pulledUpdates++;
        if (outcome.conflictCopiesCreated > 0) pushedCreates++;
      }
    }

    // 6. Process occurrence exceptions on mapped series (cancelled or modified
    //    single occurrences reported by PhoneCalendar).
    for (final ex in nativeExceptions) {
      final parentEntry = _findEntryByNativeId(nextEntries, ex.originalId);
      if (parentEntry == null) {
        if (ex.id != null) ackIds.add(ex.id!);
        continue;
      }
      final occStart = ex.originalStart!.toUtc();
      final seriesSnap = parentEntry.snapshot;
      final seriesAllDay = seriesSnap?.allDay ?? ex.allDay;

      if (ex.canceled || ex.deleted) {
        if (!_containsOccurrence(
          seriesSnap?.excludedStarts ?? const [],
          occStart,
          allDay: seriesAllDay,
        )) {
          try {
            final change = await remote.deleteOccurrence(
              id: parentEntry.quarkId,
              scope: CalendarSeriesScope.one,
              occurrenceStart: occStart,
              occurrenceAllDay: seriesAllDay,
              expectedSyncVersion: parentEntry.syncVersion,
            );
            final updatedSeries = change.series;
            if (updatedSeries != null) {
              if (updatedSeries.syncVersion > maxSyncVersion) {
                maxSyncVersion = updatedSeries.syncVersion;
              }
              final savedSeries = await _saveQuarkEventToPhone(
                containerId: containerId,
                event: updatedSeries,
                nativeId: parentEntry.nativeEventId,
                existingProjectedYear: seriesSnap?.projectedStartYear,
                nowUtc: nowUtc,
                clientUid: parentEntry.clientUid,
              );
              nextEntries[updatedSeries.id] = savedSeries;
            } else {
              nextEntries.remove(parentEntry.quarkId);
            }
            pushedUpdates++;
          } on ApiException catch (e) {
            if (e.statusCode != 400 && e.statusCode != 404) rethrow;
          }
        }
        if (ex.id != null && ex.id != parentEntry.nativeEventId) {
          ackIds.add(ex.id!);
        }
      } else {
        // Modified single occurrence on the phone!
        // Check if this exception's id was already mapped to a standalone event.
        if (ex.id != null &&
            ex.id != parentEntry.nativeEventId &&
            _findEntryByNativeId(nextEntries, ex.id) != null) {
          continue;
        }
        final interpreted = _interpretPhoneEvent(
          PhoneCalendarEvent(
            title: ex.title,
            location: ex.location,
            notes: ex.notes,
            start: ex.start,
            end: ex.end,
            allDay: ex.allDay,
            timeZone: ex.timeZone,
            reminderMinutes: ex.reminderMinutes,
          ),
          base: null,
          windowStart: windowStart,
          windowEnd: windowEnd,
        );
        final baseSeriesEvent = seriesSnap?.toCalendarEvent(
          id: parentEntry.quarkId,
          syncVersion: parentEntry.syncVersion,
        );
        final replacement = _applySnapshotToEvent(
          baseEvent: baseSeriesEvent?.copyWith(kind: CalendarEventKind.event),
          phoneSnapshot: interpreted.snapshot,
          id: parentEntry.quarkId,
        ).copyWith(repeat: CalendarRepeat.none, excludedStarts: const []);

        CalendarOccurrenceChange? change;
        try {
          change = await remote.updateOccurrence(
            id: parentEntry.quarkId,
            scope: CalendarSeriesScope.one,
            occurrenceStart: occStart,
            replacement: replacement,
            occurrenceAllDay: seriesAllDay,
            expectedSyncVersion: parentEntry.syncVersion,
          );
        } on CalendarSyncConflictException catch (conflict) {
          // Retry once with the live series syncVersion so the user's occurrence
          // edit is not dropped.
          final latestVersion = conflict.serverSyncVersion;
          change = await remote.updateOccurrence(
            id: parentEntry.quarkId,
            scope: CalendarSeriesScope.one,
            occurrenceStart: occStart,
            replacement: replacement,
            occurrenceAllDay: seriesAllDay,
            expectedSyncVersion: latestVersion,
          );
        }

        // Remove the detached native exception and persist the updated series +
        // standalone one-off event cleanly on both sides.
        await phoneCalendar.deleteEvent(containerId, ex);
        if (ex.id != null && ex.id != parentEntry.nativeEventId) {
          ackIds.add(ex.id!);
        }
        if (change.series case final updatedSeries?) {
          if (updatedSeries.syncVersion > maxSyncVersion) {
            maxSyncVersion = updatedSeries.syncVersion;
          }
          final savedSeries = await _saveQuarkEventToPhone(
            containerId: containerId,
            event: updatedSeries,
            nativeId: parentEntry.nativeEventId,
            existingProjectedYear: seriesSnap?.projectedStartYear,
            nowUtc: nowUtc,
            clientUid: parentEntry.clientUid,
          );
          nextEntries[updatedSeries.id] = savedSeries;
        }
        if (change.created case final createdOneOff?) {
          if (createdOneOff.syncVersion > maxSyncVersion) {
            maxSyncVersion = createdOneOff.syncVersion;
          }
          final savedOneOff = await _saveQuarkEventToPhone(
            containerId: containerId,
            event: createdOneOff,
            nowUtc: nowUtc,
          );
          nextEntries[createdOneOff.id] = savedOneOff;
          handledNativeIds.add(savedOneOff.nativeEventId);
        }
        pushedUpdates++;
      }
    }

    // 7. Pull brand-new Quark events (in scope & overlapping active window) to
    //    the phone.
    for (final serverEvent in serverEventsById.values) {
      if (nextEntries.containsKey(serverEvent.id)) continue;
      if (protectedBulkIds.contains(serverEvent.id) ||
          newlyBlockedDeleteIds.contains(serverEvent.id)) {
        continue;
      }
      if (!_overlapsActiveWindow(serverEvent, nowUtc)) continue;

      // Check if an unmapped native event already carries syncId `quark-<id>`
      // (for example, after an interrupted prior save).
      PhoneCalendarEvent? existingNative;
      for (final native in nativeMastersById.values) {
        if (!native.deleted &&
            !handledNativeIds.contains(native.id) &&
            native.syncId == 'quark-${serverEvent.id}') {
          existingNative = native;
          break;
        }
      }

      final savedEntry = await _saveQuarkEventToPhone(
        containerId: containerId,
        event: serverEvent,
        nativeId: existingNative?.id,
        nowUtc: nowUtc,
      );
      nextEntries[serverEvent.id] = savedEntry;
      handledNativeIds.add(savedEntry.nativeEventId);
      pulledCreates++;
    }

    // 8. Push brand-new native phone events up to Quark with idempotent
    //    `clientUid`.
    final unmappedCandidates = [
      for (final native in nativeMastersById.values)
        if (!handledNativeIds.contains(native.id)) native,
      ...unmappedNativeMasters,
    ];

    for (final native in unmappedCandidates) {
      if (native.deleted) {
        if (native.id != null) ackIds.add(native.id!);
        continue;
      }
      final interpreted = _interpretPhoneEvent(
        native,
        base: null,
        windowStart: windowStart,
        windowEnd: windowEnd,
      );
      if (!interpreted.supported) {
        skippedNative.add(
          PhoneCalendarSkippedEvent(
            nativeEventId: native.id ?? '',
            title: native.title,
            start: native.start.toUtc(),
            allDay: native.allDay,
          ),
        );
        continue;
      }

      final clientUid = _clientUidForNative(ledger, native.id);
      final toCreate = interpreted.snapshot.toCalendarEvent(id: 0);
      final created = await remote.createEvent(toCreate, clientUid: clientUid);
      if (created.syncVersion > maxSyncVersion) {
        maxSyncVersion = created.syncVersion;
      }

      final savedEntry = await _saveQuarkEventToPhone(
        containerId: containerId,
        event: created,
        nativeId: native.id,
        nowUtc: nowUtc,
        clientUid: clientUid,
      );
      nextEntries[created.id] = savedEntry;
      if (native.id != null) ackIds.add(native.id!);
      pushedCreates++;
    }

    if (ackIds.isNotEmpty) {
      await phoneCalendar.acknowledge(containerId, ackIds.toList());
    }

    final finalLedger = ledger.copyWith(
      sinceCursor: delta.cursor,
      lastSyncVersion: maxSyncVersion,
      lastSyncedAt: nowUtc,
      pendingBulkRemoval: activePending,
      clearPendingBulkRemoval: activePending == null,
      skippedNativeEvents: skippedNative,
      lastConflictCopiesCreated: conflictCopiesCreated,
      entries: nextEntries.values,
    );
    await ledgerStore.write(finalLedger);

    return PhoneCalendarSyncResult(
      ledger: finalLedger,
      access: access,
      containerRecreated: containerRecreated,
      pushedCreates: pushedCreates,
      pushedUpdates: pushedUpdates,
      pushedDeletes: pushedDeletes,
      pulledCreates: pulledCreates,
      pulledUpdates: pulledUpdates,
      pulledDeletes: pulledDeletes,
      conflictCopiesCreated: conflictCopiesCreated,
      bulkRemovalTripped: bulkRemovalTripped,
    );
  });

  // ---------------------------------------------------------------------------
  // Internal three-way merge, mapping, and fingerprinting helpers
  // ---------------------------------------------------------------------------

  static (DateTime, DateTime) _activeWindow(DateTime nowUtc) {
    final todayUtc = DateTime.utc(nowUtc.year, nowUtc.month, nowUtc.day);
    return (
      todayUtc.subtract(PhoneCalendarSyncConfig.pastWindow),
      todayUtc.add(PhoneCalendarSyncConfig.futureWindow),
    );
  }

  static bool _matchesLocalScope(
    CalendarEvent event,
    PhoneCalendarSyncLedger ledger,
  ) {
    if (event.readOnly) return false;
    if (event.isPrivate && !ledger.effectiveIncludePrivateEvents) return false;
    if (!ledger.includeHouseholdEvents &&
        !event.forMe &&
        !event.household &&
        !event.isFor(ledger.accountKey)) {
      return false;
    }
    return true;
  }

  static bool _isScopeFilteredEntry(
    PhoneCalendarLedgerEntry entry,
    PhoneCalendarSyncLedger ledger,
  ) {
    if (entry.isPrivate && !ledger.effectiveIncludePrivateEvents) return true;
    final snap = entry.snapshot;
    if (snap != null) {
      if (snap.isPrivate && !ledger.effectiveIncludePrivateEvents) return true;
      if (!ledger.includeHouseholdEvents &&
          !snap.forMe &&
          !snap.household &&
          !snap.people.contains(ledger.accountKey) &&
          (snap.people.isNotEmpty ||
              (snap.owner.isNotEmpty && snap.owner != ledger.accountKey))) {
        return true;
      }
    }
    return false;
  }

  static bool _overlapsActiveWindow(CalendarEvent event, DateTime nowUtc) {
    final (windowStart, windowEnd) = _activeWindow(nowUtc);
    if (event.repeat != CalendarRepeat.none &&
        event.repeat != CalendarRepeat.unknown) {
      final until = event.repeatUntil;
      if (until != null) {
        final untilEnd = DateTime.utc(
          until.year,
          until.month,
          until.day,
        ).add(const Duration(days: 1));
        return untilEnd.isAfter(windowStart);
      }
      return true;
    }
    return event.end.isAfter(windowStart) && event.start.isBefore(windowEnd);
  }

  static bool _snapshotOverlapsWindow(
    PhoneCalendarSyncSnapshot snap,
    DateTime windowStart,
    DateTime windowEnd,
  ) {
    if (snap.repeat != CalendarRepeat.none &&
        snap.repeat != CalendarRepeat.unknown) {
      final until = snap.repeatUntil;
      if (until != null) {
        final untilEnd = DateTime.utc(
          until.year,
          until.month,
          until.day,
        ).add(const Duration(days: 1));
        return untilEnd.isAfter(windowStart);
      }
      return true;
    }
    return snap.end.isAfter(windowStart) && snap.start.isBefore(windowEnd);
  }

  static bool _hasServerChanged(
    PhoneCalendarLedgerEntry entry,
    CalendarEvent serverEvent,
  ) {
    final serverSnap = PhoneCalendarSyncSnapshot.fromCalendarEvent(
      serverEvent,
      projectedStartYear: entry.snapshot?.projectedStartYear,
    );
    return _fingerprintSnapshot(serverSnap) != entry.remoteFingerprint;
  }

  static PhoneCalendarLedgerEntry? _findEntryByNativeId(
    Map<int, PhoneCalendarLedgerEntry> entries,
    String? nativeId,
  ) {
    if (nativeId == null || nativeId.isEmpty) return null;
    for (final entry in entries.values) {
      if (entry.nativeEventId == nativeId) return entry;
    }
    return null;
  }

  String _clientUidForNative(
    PhoneCalendarSyncLedger ledger,
    String? nativeId, {
    String suffix = '',
  }) {
    final scopePrefix = ledger.storageId.substring(0, 16);
    final rawId = (nativeId == null || nativeId.isEmpty)
        ? _generateUid()
        : nativeId.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '_');
    final combined = 'phone:$scopePrefix:$rawId$suffix';
    if (combined.length <= PhoneCalendarSyncConfig.maxClientUidLength) {
      return combined;
    }
    final digest = sha256.convert(utf8.encode(combined)).toString();
    return 'phone:$scopePrefix:$digest';
  }

  Future<PhoneCalendarLedgerEntry> _saveQuarkEventToPhone({
    required String containerId,
    required CalendarEvent event,
    String? nativeId,
    int? existingProjectedYear,
    required DateTime nowUtc,
    String? clientUid,
  }) async {
    final (:phoneEvent, :projectedYear) = toPhoneCalendarEvent(
      event,
      nativeId: nativeId,
      existingProjectedYear: existingProjectedYear,
      nowUtc: nowUtc,
    );
    final savedNativeId = await phoneCalendar.saveEvent(
      containerId,
      phoneEvent,
    );
    final snap = PhoneCalendarSyncSnapshot.fromCalendarEvent(
      event,
      projectedStartYear: projectedYear,
    );
    final fp = _fingerprintSnapshot(snap);
    return PhoneCalendarLedgerEntry(
      quarkId: event.id,
      nativeEventId: savedNativeId,
      syncVersion: event.syncVersion,
      remoteFingerprint: fp,
      nativeFingerprint: fp,
      isPrivate: event.isPrivate,
      clientUid: clientUid,
      lastTitle: event.title,
      snapshot: snap,
    );
  }

  Future<CalendarEvent?> _resolveConflictEvent(
    CalendarSyncConflictException conflict, {
    required int quarkId,
    required PhoneCalendarSyncLedger ledger,
  }) async {
    if (conflict.currentEvent != null) return conflict.currentEvent;
    final full = await remote.fetchSyncDelta(
      cursor: null,
      includeEveryone: ledger.includeHouseholdEvents,
      includePrivate: ledger.effectiveIncludePrivateEvents,
    );
    for (final e in full.events) {
      if (e.id == quarkId) return e;
    }
    return null;
  }

  Future<CalendarEvent> _restoreAndApplyPhoneEdit({
    required PhoneCalendarLedgerEntry entry,
    required PhoneCalendarSyncSnapshot phoneSnapshot,
    required PhoneCalendarSyncLedger ledger,
  }) async {
    final baseEvent = entry.snapshot?.toCalendarEvent(
      id: entry.quarkId,
      syncVersion: entry.syncVersion,
    );
    try {
      final restored = await remote.restoreEvent(entry.quarkId);
      final updated = _applySnapshotToEvent(
        baseEvent: restored,
        phoneSnapshot: phoneSnapshot,
        id: restored.id,
      );
      return await remote.updateEvent(
        updated,
        expectedSyncVersion: restored.syncVersion,
      );
    } on ApiException catch (e) {
      if (e.statusCode != 404) rethrow;
      // Event was hard-purged or inaccessible; recreate cleanly so the user's
      // phone edit is never lost.
      final fresh = _applySnapshotToEvent(
        baseEvent: baseEvent,
        phoneSnapshot: phoneSnapshot,
        id: 0,
      );
      return remote.createEvent(
        fresh,
        clientUid: _clientUidForNative(
          ledger,
          entry.nativeEventId,
          suffix: ':restored:${_generateUid()}',
        ),
      );
    }
  }

  Future<
    ({
      List<PhoneCalendarLedgerEntry> entries,
      int conflictCopiesCreated,
      bool pushedUpdate,
      bool pulledUpdate,
    })
  >
  _resolveBothEdited({
    required String containerId,
    required PhoneCalendarLedgerEntry entry,
    required CalendarEvent serverEvent,
    required PhoneCalendarEvent nativeEvent,
    required PhoneCalendarSyncSnapshot phoneSnapshot,
    required PhoneCalendarSyncLedger ledger,
    required DateTime nowUtc,
  }) async {
    final serverSnap = PhoneCalendarSyncSnapshot.fromCalendarEvent(
      serverEvent,
      projectedStartYear: entry.snapshot?.projectedStartYear,
    );

    // Equivalent edits on both sides -> already converged!
    if (_fingerprintSnapshot(serverSnap) ==
        _fingerprintSnapshot(phoneSnapshot)) {
      if (nativeEvent.dirty && nativeEvent.id != null) {
        await phoneCalendar.acknowledge(containerId, [nativeEvent.id!]);
      }
      final fp = _fingerprintSnapshot(serverSnap);
      return (
        entries: [
          entry.copyWith(
            syncVersion: serverEvent.syncVersion,
            remoteFingerprint: fp,
            nativeFingerprint: fp,
            isPrivate: serverEvent.isPrivate,
            lastTitle: serverEvent.title,
            nativeModifiedAt: nativeEvent.modified,
            snapshot: serverSnap,
          ),
        ],
        conflictCopiesCreated: 0,
        pushedUpdate: false,
        pulledUpdate: false,
      );
    }

    final base = entry.snapshot ?? serverSnap;
    final coreConflict = _hasCoreConflict(
      base: base,
      server: serverSnap,
      phone: phoneSnapshot,
    );

    if (coreConflict) {
      // Core fields (title, start/end, all-day, or recurrence rule) diverged on
      // both sides:
      // 1) Keep Quark's edit on the primary event (updating the phone).
      final primaryEntry = await _saveQuarkEventToPhone(
        containerId: containerId,
        event: serverEvent,
        nativeId: entry.nativeEventId,
        existingProjectedYear: entry.snapshot?.projectedStartYear,
        nowUtc: nowUtc,
        clientUid: entry.clientUid,
      );

      // 2) Create a second event titled "<title> (Conflict copy)" with the
      //    phone's version so no edit is silently lost.
      final copyTitle = _formatConflictCopyTitle(phoneSnapshot.title);
      final canKeepPrivate = serverEvent.isPrivate && serverEvent.mine;
      final copyCandidate = _applySnapshotToEvent(
        baseEvent: serverEvent.copyWith(isPrivate: canKeepPrivate),
        phoneSnapshot: phoneSnapshot,
        id: 0,
      ).copyWith(title: copyTitle, isPrivate: canKeepPrivate);

      final copyUid = _clientUidForNative(
        ledger,
        entry.nativeEventId,
        suffix: ':conflict:${serverEvent.syncVersion}',
      );
      final createdCopy = await remote.createEvent(
        copyCandidate,
        clientUid: copyUid,
      );

      final entries = <PhoneCalendarLedgerEntry>[primaryEntry];
      if (_matchesLocalScope(createdCopy, ledger) &&
          _overlapsActiveWindow(createdCopy, nowUtc)) {
        final copyEntry = await _saveQuarkEventToPhone(
          containerId: containerId,
          event: createdCopy,
          nowUtc: nowUtc,
          clientUid: copyUid,
        );
        entries.add(copyEntry);
      }
      return (
        entries: entries,
        conflictCopiesCreated: 1,
        pushedUpdate: false,
        pulledUpdate: true,
      );
    }

    // Non-conflicting fields changed (or both changed minor fields such as
    // location, notes, or reminderMinutes): merge automatically without
    // duplicating!
    final phoneWinsMinorTie =
        nativeEvent.modified != null &&
        serverEvent.updatedAt != null &&
        nativeEvent.modified!.isAfter(serverEvent.updatedAt!);
    final mergedSnap = _mergeNonConflicting(
      base: base,
      server: serverSnap,
      phone: phoneSnapshot,
      phoneNewer: phoneWinsMinorTie,
    );
    final mergedEvent = _applySnapshotToEvent(
      baseEvent: serverEvent,
      phoneSnapshot: mergedSnap,
      id: serverEvent.id,
    );

    CalendarEvent committedServer = serverEvent;
    var pushed = false;
    if (_fingerprintSnapshot(mergedSnap) != _fingerprintSnapshot(serverSnap)) {
      try {
        committedServer = await remote.updateEvent(
          mergedEvent,
          expectedSyncVersion: serverEvent.syncVersion,
        );
        pushed = true;
      } on CalendarSyncConflictException catch (retryConflict) {
        if (retryConflict.currentEvent != null) {
          committedServer = retryConflict.currentEvent!;
        }
      }
    }

    final savedEntry = await _saveQuarkEventToPhone(
      containerId: containerId,
      event: committedServer,
      nativeId: entry.nativeEventId,
      existingProjectedYear: mergedSnap.projectedStartYear,
      nowUtc: nowUtc,
      clientUid: entry.clientUid,
    );
    return (
      entries: [savedEntry],
      conflictCopiesCreated: 0,
      pushedUpdate: pushed,
      pulledUpdate: true,
    );
  }

  static bool _hasCoreConflict({
    required PhoneCalendarSyncSnapshot base,
    required PhoneCalendarSyncSnapshot server,
    required PhoneCalendarSyncSnapshot phone,
  }) {
    final serverChangedTitle = server.title != base.title;
    final phoneChangedTitle = phone.title != base.title;
    if (serverChangedTitle &&
        phoneChangedTitle &&
        server.title != phone.title) {
      return true;
    }

    final baseWhen = _whenSignature(base);
    final serverWhen = _whenSignature(server);
    final phoneWhen = _whenSignature(phone);
    final serverChangedWhen = serverWhen != baseWhen;
    final phoneChangedWhen = phoneWhen != baseWhen;
    if (serverChangedWhen && phoneChangedWhen && serverWhen != phoneWhen) {
      return true;
    }

    return false;
  }

  static String _whenSignature(PhoneCalendarSyncSnapshot s) => jsonEncode({
    'start': s.allDay
        ? _dateIso(s.start)
        : _secondUtc(s.start).toIso8601String(),
    'end': s.allDay ? _dateIso(s.end) : _secondUtc(s.end).toIso8601String(),
    'allDay': s.allDay,
    'repeat': s.repeat.name,
    'interval': s.repeat == CalendarRepeat.none ? 1 : s.repeatInterval,
    'weekdays': s.repeat == CalendarRepeat.weekly ? s.repeatWeekdays : const [],
    'monthlyBy': s.repeat == CalendarRepeat.monthly
        ? s.repeatMonthlyBy.name
        : CalendarMonthlyBy.date.name,
    'until': s.repeat == CalendarRepeat.none || s.repeatUntil == null
        ? null
        : _dateIso(s.repeatUntil!),
  });

  static PhoneCalendarSyncSnapshot _mergeNonConflicting({
    required PhoneCalendarSyncSnapshot base,
    required PhoneCalendarSyncSnapshot server,
    required PhoneCalendarSyncSnapshot phone,
    required bool phoneNewer,
  }) {
    T pickMinor<T>(T baseVal, T serverVal, T phoneVal) {
      final sChanged = serverVal != baseVal;
      final pChanged = phoneVal != baseVal;
      if (sChanged && !pChanged) return serverVal;
      if (pChanged && !sChanged) return phoneVal;
      if (sChanged && pChanged) return phoneNewer ? phoneVal : serverVal;
      return serverVal;
    }

    final serverChangedWhen = _whenSignature(server) != _whenSignature(base);
    final chosenWhen = serverChangedWhen ? server : phone;

    final mergedExclusions = <DateTime>{
      ...server.excludedStarts,
      ...phone.excludedStarts,
    }.toList()..sort();

    return PhoneCalendarSyncSnapshot(
      title: server.title != base.title ? server.title : phone.title,
      location: pickMinor(base.location, server.location, phone.location),
      notes: pickMinor(base.notes, server.notes, phone.notes),
      start: chosenWhen.start,
      end: chosenWhen.end,
      allDay: chosenWhen.allDay,
      timeZone: chosenWhen.allDay
          ? ''
          : pickMinor(base.timeZone, server.timeZone, phone.timeZone),
      repeat: chosenWhen.repeat,
      repeatInterval: chosenWhen.repeatInterval,
      repeatWeekdays: chosenWhen.repeatWeekdays,
      repeatMonthlyBy: chosenWhen.repeatMonthlyBy,
      repeatUntil: chosenWhen.repeatUntil,
      excludedStarts: chosenWhen.repeat == CalendarRepeat.none
          ? const []
          : mergedExclusions,
      reminderMinutes: pickMinor(
        base.reminderMinutes,
        server.reminderMinutes,
        phone.reminderMinutes,
      ),
      usesNoYearSentinel: chosenWhen.usesNoYearSentinel,
      projectedStartYear: chosenWhen.projectedStartYear,
      people: server.people,
      household: server.household,
      colorIndex: server.colorIndex,
      autoColor: server.autoColor,
      kind: server.kind,
      isPrivate: server.isPrivate,
      owner: server.owner,
      mine: server.mine,
      forMe: server.forMe,
      updatedAt: server.updatedAt,
    );
  }

  static CalendarEvent _applySnapshotToEvent({
    required CalendarEvent? baseEvent,
    required PhoneCalendarSyncSnapshot phoneSnapshot,
    required int id,
  }) {
    final baseKind = baseEvent?.kind ?? phoneSnapshot.kind;
    // Special kinds (`birthday`, `anniversary`) require an all-day yearly
    // event with interval 1 on Quark (`internal/calendar/events.go`).
    final validForSpecialKind =
        phoneSnapshot.allDay &&
        phoneSnapshot.repeat == CalendarRepeat.yearly &&
        phoneSnapshot.repeatInterval == 1;
    final resolvedKind = baseKind.isSpecial && validForSpecialKind
        ? baseKind
        : CalendarEventKind.event;

    if (baseEvent == null) {
      return phoneSnapshot.toCalendarEvent(id: id).copyWith(kind: resolvedKind);
    }
    return baseEvent.copyWith(
      id: id,
      title: phoneSnapshot.title,
      location: phoneSnapshot.location,
      notes: phoneSnapshot.notes,
      start: phoneSnapshot.start,
      end: phoneSnapshot.end,
      allDay: phoneSnapshot.allDay,
      timeZone: phoneSnapshot.allDay ? '' : phoneSnapshot.timeZone,
      repeat: phoneSnapshot.repeat,
      repeatInterval: phoneSnapshot.repeatInterval,
      repeatWeekdays: phoneSnapshot.repeatWeekdays,
      repeatMonthlyBy: phoneSnapshot.repeatMonthlyBy,
      repeatUntil: phoneSnapshot.repeatUntil,
      clearRepeatUntil: phoneSnapshot.repeatUntil == null,
      excludedStarts: phoneSnapshot.excludedStarts,
      reminderMinutes: phoneSnapshot.reminderMinutes,
      clearReminder: phoneSnapshot.reminderMinutes == null,
      kind: resolvedKind,
    );
  }

  static String _formatConflictCopyTitle(String rawTitle) {
    const suffix = PhoneCalendarSyncConfig.conflictCopySuffix;
    final trimmed = rawTitle.trim().isEmpty ? 'Untitled' : rawTitle.trim();
    const maxBase = PhoneCalendarSyncConfig.maxTitleLength - suffix.length;
    final base = _clampText(trimmed, maxBase);
    return '$base$suffix';
  }

  /// Projects a Quark [CalendarEvent] to a native [PhoneCalendarEvent],
  /// converting sentinel year `1604` birthdays and anniversaries into
  /// current-year yearly recurring all-day events (#4890, #5484).
  static ({PhoneCalendarEvent phoneEvent, int? projectedYear})
  toPhoneCalendarEvent(
    CalendarEvent event, {
    String? nativeId,
    int? existingProjectedYear,
    required DateTime nowUtc,
  }) {
    final is1604 =
        event.allDay &&
        event.repeat == CalendarRepeat.yearly &&
        event.start.year == CalendarEventKind.noYear;
    int? projectedYear;
    late final DateTime startUtc;
    late final DateTime endUtc;

    if (is1604) {
      projectedYear = _projectedYearForMonthDay(
        event.start.month,
        event.start.day,
        existingProjectedYear ?? nowUtc.year,
      );
      final spanDays = math.max(
        1,
        DateTime.utc(event.end.year, event.end.month, event.end.day)
            .difference(
              DateTime.utc(
                event.start.year,
                event.start.month,
                event.start.day,
              ),
            )
            .inDays,
      );
      startUtc = DateTime.utc(
        projectedYear,
        event.start.month,
        event.start.day,
      );
      endUtc = startUtc.add(Duration(days: spanDays));
    } else if (event.allDay) {
      startUtc = DateTime.utc(
        event.start.year,
        event.start.month,
        event.start.day,
      );
      final rawEnd = DateTime.utc(
        event.end.year,
        event.end.month,
        event.end.day,
      );
      endUtc = rawEnd.isAfter(startUtc)
          ? rawEnd
          : startUtc.add(const Duration(days: 1));
    } else {
      startUtc = _secondUtc(event.start);
      final rawEnd = _secondUtc(event.end);
      endUtc = rawEnd.isAfter(startUtc)
          ? rawEnd
          : startUtc.add(const Duration(minutes: 30));
    }

    final repeat = toPhoneRepeat(event, anchorStartUtc: startUtc);
    final exclusions = [
      for (final ex in event.excludedStarts)
        event.allDay ? DateTime.utc(ex.year, ex.month, ex.day) : _secondUtc(ex),
    ]..sort();

    return (
      phoneEvent: PhoneCalendarEvent(
        id: nativeId,
        syncId: 'quark-${event.id}',
        title: event.title,
        location: event.location,
        notes: event.notes,
        start: startUtc,
        end: endUtc,
        allDay: event.allDay,
        timeZone: event.allDay ? '' : event.timeZone,
        repeat: repeat,
        excludedStarts: exclusions,
        reminderMinutes: event.reminderMinutes,
      ),
      projectedYear: projectedYear,
    );
  }

  /// Maps Quark's repeat fields onto [PhoneCalendarRepeat] (and round-trips
  /// through [PhoneCalendarRrule]).
  static PhoneCalendarRepeat? toPhoneRepeat(
    CalendarEvent event, {
    required DateTime anchorStartUtc,
  }) {
    if (event.repeat == CalendarRepeat.none ||
        event.repeat == CalendarRepeat.unknown) {
      return null;
    }
    final interval = event.repeatInterval.clamp(
      1,
      CalendarEventDraft.maxRepeatInterval,
    );
    final until = event.repeatUntil == null
        ? null
        : DateTime.utc(
            event.repeatUntil!.year,
            event.repeatUntil!.month,
            event.repeatUntil!.day,
            23,
            59,
            59,
          );
    return switch (event.repeat) {
      CalendarRepeat.daily => PhoneCalendarRepeat(
        frequency: PhoneCalendarFrequency.daily,
        interval: interval,
        until: until,
      ),
      CalendarRepeat.weekly => PhoneCalendarRepeat(
        frequency: PhoneCalendarFrequency.weekly,
        interval: interval,
        weekdays: CalendarEventDraft.canonicalWeekdays(event.repeatWeekdays),
        until: until,
      ),
      CalendarRepeat.monthly => switch (event.repeatMonthlyBy) {
        CalendarMonthlyBy.date => PhoneCalendarRepeat(
          frequency: PhoneCalendarFrequency.monthly,
          interval: interval,
          until: until,
        ),
        CalendarMonthlyBy.weekday => PhoneCalendarRepeat(
          frequency: PhoneCalendarFrequency.monthly,
          interval: interval,
          weekdays: [anchorStartUtc.weekday],
          weekOrdinal: ((anchorStartUtc.day - 1) ~/ 7) + 1,
          until: until,
        ),
        CalendarMonthlyBy.lastWeekday => PhoneCalendarRepeat(
          frequency: PhoneCalendarFrequency.monthly,
          interval: interval,
          weekdays: [anchorStartUtc.weekday],
          weekOrdinal: -1,
          until: until,
        ),
      },
      CalendarRepeat.yearly => PhoneCalendarRepeat(
        frequency: PhoneCalendarFrequency.yearly,
        interval: interval,
        until: until,
      ),
      CalendarRepeat.none || CalendarRepeat.unknown => null,
    };
  }

  /// Checks whether [native]'s repeat rule can be represented losslessly by
  /// Quark's repeat model, canonicalizing via [PhoneCalendarRrule] (#5484).
  static bool isPhoneRepeatSupported(PhoneCalendarEvent native) {
    final rawRepeat = native.repeat;
    if (rawRepeat == null) return true;
    if (!rawRepeat.supported) return false;
    final roundTripped = PhoneCalendarRrule.decode(
      PhoneCalendarRrule.encode(rawRepeat),
    );
    if (!roundTripped.supported) return false;
    if (roundTripped.interval < 1 ||
        roundTripped.interval > CalendarEventDraft.maxRepeatInterval) {
      return false;
    }

    return switch (roundTripped.frequency) {
      PhoneCalendarFrequency.daily =>
        roundTripped.weekdays.isEmpty &&
            roundTripped.monthDays.isEmpty &&
            roundTripped.months.isEmpty &&
            roundTripped.weekOrdinal == null,
      PhoneCalendarFrequency.weekly =>
        roundTripped.monthDays.isEmpty &&
            roundTripped.months.isEmpty &&
            roundTripped.weekOrdinal == null,
      PhoneCalendarFrequency.monthly =>
        roundTripped.months.isEmpty &&
            ((roundTripped.weekdays.isEmpty &&
                    roundTripped.weekOrdinal == null &&
                    roundTripped.monthDays.length <= 1) ||
                (roundTripped.monthDays.isEmpty &&
                    roundTripped.weekdays.length == 1 &&
                    (roundTripped.weekOrdinal == -1 ||
                        (roundTripped.weekOrdinal != null &&
                            roundTripped.weekOrdinal! >= 1 &&
                            roundTripped.weekOrdinal! <= 5)))),
      PhoneCalendarFrequency.yearly =>
        roundTripped.weekdays.isEmpty &&
            roundTripped.weekOrdinal == null &&
            roundTripped.monthDays.length <= 1 &&
            roundTripped.months.length <= 1,
    };
  }

  static ({bool supported, PhoneCalendarSyncSnapshot snapshot})
  _interpretPhoneEvent(
    PhoneCalendarEvent native, {
    required PhoneCalendarSyncSnapshot? base,
    required DateTime windowStart,
    required DateTime windowEnd,
    List<DateTime> detachedOccurrenceStarts = const [],
  }) {
    if (!isPhoneRepeatSupported(native)) {
      return (
        supported: false,
        snapshot:
            base ??
            PhoneCalendarSyncSnapshot(
              title: native.title,
              start: native.start.toUtc(),
              end: native.end.toUtc(),
              allDay: native.allDay,
            ),
      );
    }

    var repeat = CalendarRepeat.none;
    var repeatInterval = 1;
    var repeatWeekdays = const <int>[];
    var repeatMonthlyBy = CalendarMonthlyBy.date;
    DateTime? repeatUntil;

    if (native.repeat case final r?) {
      final canonical = PhoneCalendarRrule.decode(PhoneCalendarRrule.encode(r));
      repeatInterval = canonical.interval.clamp(
        1,
        CalendarEventDraft.maxRepeatInterval,
      );
      if (canonical.until case final u?) {
        repeatUntil = DateTime.utc(u.year, u.month, u.day);
      }
      switch (canonical.frequency) {
        case PhoneCalendarFrequency.daily:
          repeat = CalendarRepeat.daily;
        case PhoneCalendarFrequency.weekly:
          repeat = CalendarRepeat.weekly;
          final normalizedDays = CalendarEventDraft.canonicalWeekdays(
            canonical.weekdays,
          );
          final anchorWeekday = native.start.toUtc().weekday;
          // Normalize single-weekday weekly rules matching the start's weekday
          // to matches base representation when equivalent.
          if (normalizedDays.length == 1 &&
              normalizedDays.single == anchorWeekday &&
              (base == null || base.repeatWeekdays.isEmpty)) {
            repeatWeekdays = const [];
          } else {
            repeatWeekdays = normalizedDays;
          }
        case PhoneCalendarFrequency.monthly:
          repeat = CalendarRepeat.monthly;
          if (canonical.weekOrdinal == -1) {
            repeatMonthlyBy = CalendarMonthlyBy.lastWeekday;
          } else if (canonical.weekOrdinal != null &&
              canonical.weekOrdinal! >= 1) {
            repeatMonthlyBy = CalendarMonthlyBy.weekday;
          } else {
            repeatMonthlyBy = CalendarMonthlyBy.date;
          }
        case PhoneCalendarFrequency.yearly:
          repeat = CalendarRepeat.yearly;
      }
    }

    late final DateTime startUtc;
    late final DateTime endUtc;
    var usesNoYearSentinel = false;
    int? projectedYear;

    if (native.allDay) {
      final rawStart = DateTime.utc(
        native.start.year,
        native.start.month,
        native.start.day,
      );
      final rawEnd = DateTime.utc(
        native.end.year,
        native.end.month,
        native.end.day,
      );
      final spanDays = math.max(1, rawEnd.difference(rawStart).inDays);

      // Preserve sentinel year 1604 if the event started as a 1604 yearly
      // all-day event and wasn't changed to a specific non-recurring year.
      if (base != null &&
          base.usesNoYearSentinel &&
          repeat == CalendarRepeat.yearly &&
          repeatInterval == 1) {
        usesNoYearSentinel = true;
        projectedYear = rawStart.year;
        startUtc = DateTime.utc(
          CalendarEventKind.noYear,
          rawStart.month,
          rawStart.day,
        );
        endUtc = startUtc.add(Duration(days: spanDays));
      } else {
        startUtc = rawStart;
        endUtc = rawStart.add(Duration(days: spanDays));
      }
    } else {
      startUtc = _secondUtc(native.start);
      final rawEnd = _secondUtc(native.end);
      endUtc = rawEnd.isAfter(startUtc)
          ? rawEnd
          : startUtc.add(const Duration(minutes: 30));
    }

    if (repeatUntil != null) {
      final minUntil = DateTime.utc(
        startUtc.year,
        startUtc.month,
        startUtc.day,
      );
      if (repeatUntil.isBefore(minUntil)) {
        repeatUntil = minUntil;
      }
    }

    final rawTitle = native.title.trim();
    final title = _clampText(
      rawTitle.isEmpty ? 'Untitled' : rawTitle,
      PhoneCalendarSyncConfig.maxTitleLength,
    );
    final location = _clampText(
      native.location.trim(),
      PhoneCalendarSyncConfig.maxLocationLength,
    );
    final notes = _clampText(
      native.notes,
      PhoneCalendarSyncConfig.maxNotesLength,
    );
    final timeZone = native.allDay
        ? ''
        : (native.timeZone.trim().isNotEmpty
              ? native.timeZone.trim()
              : (base?.timeZone ?? ''));

    int? reminderMinutes = native.reminderMinutes;
    if (reminderMinutes != null) {
      final minReminder = native.allDay
          ? PhoneCalendarSyncConfig.minAllDayReminderMinutes
          : 0;
      reminderMinutes = reminderMinutes.clamp(
        minReminder,
        PhoneCalendarSyncConfig.maxReminderMinutes,
      );
    }

    final exclusions = repeat == CalendarRepeat.none
        ? const <DateTime>[]
        : _resolveNativeExcludedStarts(
            native: native,
            base: base,
            repeat: repeat,
            repeatInterval: repeatInterval,
            repeatWeekdays: repeatWeekdays,
            repeatMonthlyBy: repeatMonthlyBy,
            repeatUntil: repeatUntil,
            windowStart: windowStart,
            windowEnd: windowEnd,
            detachedOccurrenceStarts: detachedOccurrenceStarts,
          );

    return (
      supported: true,
      snapshot: PhoneCalendarSyncSnapshot(
        title: title,
        location: location,
        notes: notes,
        start: startUtc,
        end: endUtc,
        allDay: native.allDay,
        timeZone: timeZone,
        repeat: repeat,
        repeatInterval: repeat == CalendarRepeat.none ? 1 : repeatInterval,
        repeatWeekdays: repeat == CalendarRepeat.weekly
            ? repeatWeekdays
            : const [],
        repeatMonthlyBy: repeat == CalendarRepeat.monthly
            ? repeatMonthlyBy
            : CalendarMonthlyBy.date,
        repeatUntil: repeat == CalendarRepeat.none ? null : repeatUntil,
        excludedStarts: exclusions,
        reminderMinutes: reminderMinutes,
        usesNoYearSentinel: usesNoYearSentinel,
        projectedStartYear: projectedYear,
        people: base?.people ?? const [],
        household: base?.household ?? false,
        colorIndex: base?.colorIndex,
        autoColor: base?.autoColor ?? true,
        kind:
            base != null &&
                base.kind.isSpecial &&
                native.allDay &&
                repeat == CalendarRepeat.yearly &&
                repeatInterval == 1
            ? base.kind
            : CalendarEventKind.event,
        isPrivate: base?.isPrivate ?? false,
        owner: base?.owner ?? '',
        mine: base?.mine ?? true,
        forMe: base?.forMe ?? true,
        updatedAt: base?.updatedAt,
      ),
    );
  }

  static List<DateTime> _resolveNativeExcludedStarts({
    required PhoneCalendarEvent native,
    required PhoneCalendarSyncSnapshot? base,
    required CalendarRepeat repeat,
    required int repeatInterval,
    required List<int> repeatWeekdays,
    required CalendarMonthlyBy repeatMonthlyBy,
    required DateTime? repeatUntil,
    required DateTime windowStart,
    required DateTime windowEnd,
    required List<DateTime> detachedOccurrenceStarts,
  }) {
    DateTime norm(DateTime dt) => native.allDay
        ? DateTime.utc(dt.year, dt.month, dt.day)
        : _secondUtc(dt);

    // Android reports excludedStarts directly.
    if (native.occurrenceStarts == null) {
      final list = [for (final ex in native.excludedStarts) norm(ex)]..sort();
      final deduped = <DateTime>[];
      for (final ex in list) {
        if (!_containsOccurrence(deduped, ex, allDay: native.allDay)) {
          deduped.add(ex);
        }
      }
      return deduped;
    }

    // iOS reports the live occurrenceStarts within [windowStart, windowEnd)
    // instead of excludedStarts. Any expected occurrence inside that window
    // missing from both occurrenceStarts and detachedOccurrenceStarts was
    // removed on the iPhone.
    final kept = [for (final ex in base?.excludedStarts ?? const []) norm(ex)];
    if (!native.allDay && native.timeZone.isNotEmpty) {
      // Only infer missing UTC occurrences directly when wall-clock matches or
      // all-day dates are used.
    }
    final probeEvent = CalendarEvent(
      id: 0,
      title: native.title,
      start: native.start.toUtc(),
      end: native.end.toUtc(),
      allDay: native.allDay,
      repeat: repeat,
      repeatInterval: repeatInterval,
      repeatWeekdays: repeatWeekdays,
      repeatMonthlyBy: repeatMonthlyBy,
      repeatUntil: repeatUntil,
    );
    final localFrom = native.allDay
        ? DateTime(windowStart.year, windowStart.month, windowStart.day)
        : windowStart.toLocal();
    final localTo = native.allDay
        ? DateTime(windowEnd.year, windowEnd.month, windowEnd.day)
        : windowEnd.toLocal();
    final expected = expandOccurrences(
      [probeEvent],
      localFrom,
      localTo,
      showPeople: false,
    );
    final present = [for (final s in native.occurrenceStarts!) norm(s)];
    final detached = [for (final s in detachedOccurrenceStarts) norm(s)];

    for (final item in expected) {
      final candidate = native.allDay
          ? DateTime.utc(item.start.year, item.start.month, item.start.day)
          : _secondUtc(item.start);
      if (candidate.isBefore(windowStart) || !candidate.isBefore(windowEnd)) {
        continue;
      }
      if (!_containsOccurrence(present, candidate, allDay: native.allDay) &&
          !_containsOccurrence(detached, candidate, allDay: native.allDay) &&
          !_containsOccurrence(kept, candidate, allDay: native.allDay)) {
        kept.add(candidate);
      }
    }
    kept.sort();
    return kept;
  }

  static bool _containsOccurrence(
    Iterable<DateTime> starts,
    DateTime target, {
    required bool allDay,
  }) {
    for (final s in starts) {
      if (allDay) {
        if (s.year == target.year &&
            s.month == target.month &&
            s.day == target.day) {
          return true;
        }
      } else if (_secondUtc(s) == _secondUtc(target)) {
        return true;
      }
    }
    return false;
  }

  static int _projectedYearForMonthDay(int month, int day, int preferredYear) {
    if (month != DateTime.february || day != 29) return preferredYear;
    var y = preferredYear;
    while (!CalendarDates.isLeapYear(y)) {
      y--;
    }
    return y;
  }

  static String _fingerprintSnapshot(PhoneCalendarSyncSnapshot s) {
    final repeats =
        s.repeat != CalendarRepeat.none && s.repeat != CalendarRepeat.unknown;
    final weekdays = s.repeat == CalendarRepeat.weekly
        ? CalendarEventDraft.canonicalWeekdays(s.repeatWeekdays)
        : const <int>[];
    final singleDefaultWeekday =
        s.repeat == CalendarRepeat.weekly &&
        weekdays.length == 1 &&
        weekdays.single == s.start.toUtc().weekday;
    final canonicalWeekdays = singleDefaultWeekday ? const <int>[] : weekdays;
    final exclusions = repeats
        ? ([
            for (final ex in s.excludedStarts)
              s.allDay ? _dateIso(ex) : _secondUtc(ex).toIso8601String(),
          ]..sort())
        : const <String>[];

    final payload = jsonEncode({
      'title': s.title.trim(),
      'location': s.location.trim(),
      'notes': s.notes,
      'start': s.allDay
          ? _dateIso(s.start)
          : _secondUtc(s.start).toIso8601String(),
      'end': s.allDay ? _dateIso(s.end) : _secondUtc(s.end).toIso8601String(),
      'allDay': s.allDay,
      'timeZone': s.allDay ? '' : s.timeZone,
      'repeat': repeats ? s.repeat.name : 'none',
      'interval': repeats ? s.repeatInterval : 1,
      'weekdays': canonicalWeekdays,
      'monthlyBy': s.repeat == CalendarRepeat.monthly
          ? s.repeatMonthlyBy.name
          : CalendarMonthlyBy.date.name,
      'until': repeats && s.repeatUntil != null
          ? _dateIso(s.repeatUntil!)
          : null,
      'exclusions': exclusions,
      'reminder': s.reminderMinutes,
    });
    return sha256.convert(utf8.encode(payload)).toString();
  }

  static String _dateIso(DateTime dt) =>
      DateTime.utc(dt.year, dt.month, dt.day).toIso8601String();

  static DateTime _secondUtc(DateTime dt) {
    final u = dt.toUtc();
    return DateTime.utc(u.year, u.month, u.day, u.hour, u.minute, u.second);
  }

  static String _clampText(String text, int maxRunes) {
    final runes = text.runes;
    if (runes.length <= maxRunes) return text;
    return String.fromCharCodes(runes.take(maxRunes));
  }
}
